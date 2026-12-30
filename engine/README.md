# Arkt engine

`$CHROMIUM_ROOT` is the directory that holds the Chromium build environment: `depot_tools/` and the checkout in
`chromium/src` (pinned to the tag in `$PIN`). It needs well over 100 GB free; any local or external disk works.
Every doc in this repo uses these variables:

    export REPO=/path/to/arkt                      # root of this repository
    export CHROMIUM_ROOT=/path/to/arkt-chromium    # depot_tools/ and chromium/src live here
    export CR=$CHROMIUM_ROOT/chromium/src
    export PATH=$CHROMIUM_ROOT/depot_tools:$PATH
    export PIN=156.0.8078.48                       # pinned Chromium tag; changed only by a rebase (REBASE.md)

- `arkt/` is symlinked into the Chromium checkout as `src/arkt`. Our own sources only.
- `patches/chromium/*.patch` are the only upstream edits, applied in the order listed in `.patches`.
- //arkt is wired into the build by patch 0001: `//chrome/browser:core` (Mac) depends on `//arkt/browser`.

## Link the overlay

Once per checkout (both commands are safe to re-run):

    ln -sfn $REPO/engine/arkt $CR/arkt
    grep -qx /arkt $CR/.git/info/exclude || echo /arkt >> $CR/.git/info/exclude

## Apply

Fresh checkout at the pinned tag; stops at the first patch that fails to apply. It refuses to run if branch `arkt` already exists and its commit count differs from `.patches`, because `checkout -B` would discard commits that were never exported. It compares counts only, so an amended commit that was not exported is not detected; always run Export after editing upstream files.

    n_commits=$(git -C $CR rev-list --count $PIN..arkt 2>/dev/null || echo 0)
    n_patches=$(wc -l < $REPO/engine/patches/chromium/.patches | tr -d ' ')
    if git -C $CR rev-parse -q --verify arkt >/dev/null && [ "$n_commits" != "$n_patches" ]; then
      echo "arkt has unexported commits; run Export first"
    else
      git -C $CR checkout -B arkt ${PIN:?}
      for p in $(cat $REPO/engine/patches/chromium/.patches); do
        git -C $CR am -3 "$REPO/engine/patches/chromium/$p" || { echo "stopped at $p"; break; }
      done
    fi

## Export

After editing upstream files (one commit per patch on branch `arkt`). Patches are written to a temp dir first and replace the old ones only if `format-patch` succeeds and produced at least one patch; otherwise the existing patches are kept:

    tmp=$(mktemp -d)
    if git -C $CR format-patch --no-numbered --zero-commit --no-signature -o $tmp $PIN..arkt; then
      if [ -z "$(find $tmp -name '*.patch')" ]; then
        echo "no commits to export"
      else
        find $REPO/engine/patches/chromium -name '*.patch' -delete &&
          find $tmp -name '*.patch' -exec mv {} $REPO/engine/patches/chromium/ \; &&
          (cd $REPO/engine/patches/chromium && find . -name '*.patch' | sed 's|^\./||' | sort > .patches)
      fi
    fi
    rm -rf $tmp

## Rebase onto a new Chromium tag

The pin moves by rebase only, following `engine/REBASE.md` step by step, tracked in an issue opened from the
"Chromium rebase" template. In short:

- Trigger and deadline: the "Policy" list in `engine/REBASE.md` section 1 (security releases within 7 days). A
  security release whose patches apply cleanly and whose overlay builds unchanged takes the fast path (fewer checks).
- Procedure: save branch `arkt` as `arkt-<old tag>`, fetch the new tag (shallow), create a new `arkt` on it and
  apply `.patches` with `git am -3`, resolving conflicts inside each patch's own commit; `gclient sync` with
  `--revision src@refs/tags/<new tag>` (never without it); set `PIN` above to the new tag and run Export. A rebase
  re-exports every patch, so announce it like any `.patches` change (`CONTRIBUTING.md`, section 8).
- Gate: `git -C $CR rev-list --count $PIN..arkt` equals the `.patches` line count, the patch budget holds (under 30
  patch files, no new patch, hot-file hunks not grown) and the budget table is updated.
- Checks: rebuild `out/Spike` and `out/Arkt`, then the engine smoke (design section 5, testing item 5), the W5b
  smoke matrix, Web Store install and extension popup, web identity (below), the keychain item string, and
  1Password once #23 records a GO. Re-sign (notarize once #125 lands), keep the previous bundle for rollback,
  install, record time and disk in the rebase log.

## Launch flags (every test launch)

Every test launch of a built engine (`out/Spike`, `out/Arkt`, or an installed test bundle) passes both of these:

- `--use-mock-keychain`: an in-memory fake keychain, so a test run never reads, creates or changes an item in the
  login keychain and never shows a keychain prompt. The fake keychain answers with one fixed password
  (`FakeKeychainV2`, `"mock_password"`), so cookies and saved passwords are still encrypted (`v10` values) and a
  relaunch of the same test profile reads them back; they are not readable with a real profile's key, and nothing
  reaches the login keychain (#512 checked both the encrypted rows and the relaunch).
- `--user-data-dir=<test profile>`: a throwaway profile under `$CHROMIUM_ROOT/profiles` (or
  `~/Library/Application Support/ArktTest` for an installed bundle), never a real browser profile.

Usual companions: `--no-first-run --no-default-browser-check --enable-logging=stderr`. For example:

    "$CR/out/Spike/Chromium.app/Contents/MacOS/Chromium" --user-data-dir=$CHROMIUM_ROOT/profiles/<name> \
      --use-mock-keychain --no-first-run --no-default-browser-check --enable-logging=stderr <url>

Without the mock flag the product stores its encryption key in the login keychain as the generic password
"Arkt Safe Storage" (account "Arkt"); patch 0003 renames Chromium's "Chromium Safe Storage" item. Only a maintainer
runs a build without `--use-mock-keychain`, and only for the one release check that needs the real item.

## Web identity (check on every rebase)

Sites must see Arkt as Chrome. Issue #9 owns the product side; the checks run in the week-2 plan
(`docs/plans/2026-10-23-engine-week2.md`, Task W2 Step 3 and Task W10 Step 2).

- The engine sends Chromium's stock reduced user agent for the pinned milestone, unchanged:
  `Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/<major>.0.0.0 Safari/537.36`.
  No patch touches it, and no `Arkt` token is added anywhere sites can read it.
- The client hints follow from the branding: with our branding file the build is `CHROMIUM_BRANDING`, so
  `Sec-CH-UA` and `navigator.userAgentData.brands` carry `Chromium` plus a GREASE brand and no product brand
  (for 156: `"Not:A-Brand";v="8", "Chromium";v="156"`). No "Google Chrome" brand: it would take a patch
  (`ChromeContentBrowserClient::GetUserAgentMetadata`), and it does not remove the Web Store "Switch to Chrome"
  banner, which shows even with that brand sent (#9; week-3 results, "#9: Web identity"). The banner is expected and
  is not a regression.
- Never set `is_chrome_branded`: it turns on Google-only code paths, and with our branding file it would add
  `PRODUCT_FULLNAME` ("Arkt") to the brand list. The branding file alone never changes the brands.
- Never pass `--user-agent`, in any launch or test: it replaces the UA string but not the client hints, so the two
  disagree, and it hides what the build really sends.

After a rebase, on the rebuilt and installed bundle (launched with `--remote-debugging-port=9333`; the CDP helper
`engine/tools/cdp.mjs` comes with week-2 Task W0):

    node $REPO/engine/tools/cdp.mjs example.com 'navigator.userAgent'
    node $REPO/engine/tools/cdp.mjs example.com 'navigator.userAgentData.brands.map(b=>b.brand)'
    node $REPO/engine/tools/cdp.mjs example.com 'navigator.userAgentData.getHighEntropyValues(["fullVersionList"]).then(v=>v.fullVersionList.map(b=>b.brand))'

Then the request headers, on a loopback echo page (no external echo service; it asks for the high-entropy hints with
`Accept-CH`, so load it twice):

    node -e 'require("http").createServer((q,r)=>{r.setHeader("Accept-CH","Sec-CH-UA-Full-Version-List");r.end(JSON.stringify(q.headers,null,1))}).listen(9480,"127.0.0.1")' & ECHO=$!
    node $REPO/engine/tools/cdp.mjs --navigate type:page http://127.0.0.1:9480/
    node $REPO/engine/tools/cdp.mjs --navigate 127.0.0.1:9480 http://127.0.0.1:9480/
    node $REPO/engine/tools/cdp.mjs 127.0.0.1:9480 'document.body.innerText'
    kill $ECHO

Expected: the UA is exactly the stock reduced string above with `Chrome/<new major>.0.0.0 Safari/537.36` for the new
milestone; `brands`, `fullVersionList`, `sec-ch-ua` and `sec-ch-ua-full-version-list` each list exactly `Chromium`
(new major, and the full version in the full lists) and one GREASE brand; no `Arkt` and no other product brand
anywhere; `user-agent` in the echoed headers equals `navigator.userAgent`.

The dev engine (`FakeEngine`, WKWebView) is not Chrome and does not pretend to be: it keeps WebKit's own UA and
appends `Version/<installed Safari version> Safari/605.1.15` through `applicationNameForUserAgent`, read from the
installed Safari at launch, so test pages get the same markup Safari gets. Setting `customUserAgent` instead would
replace WebKit's platform and engine tokens with a hand-written copy that drifts.

## Release build (out/Arkt)

A self-contained, Arkt-branded, non-component build in its own output directory (`$REL=$CR/out/Arkt`). It shares no
objects with the component build in `out/Spike`. Branding comes from the GN arg `branding_file_path`, which points at
`arkt/branding/BRANDING` (no patch): it renames the app (`Arkt.app`), the framework (`Arkt Framework`), the helpers
(`Arkt Helper*.app`) and the bundle id (`dev.arkt.Arkt`, #73 and #128; helpers and the framework derive theirs from it). UI strings stay Chromium's; the icons are Arkt's (see "Icons" below).

`$REL/args.gn`:

    is_debug = false
    is_component_build = false
    is_official_build = false     # official turns on PGO/ThinLTO and adds hours
    chrome_pgo_phase = 0
    symbol_level = 0
    blink_symbol_level = 0
    v8_symbol_level = 0
    dcheck_always_on = false
    target_cpu = "arm64"
    use_siso = true
    branding_file_path = "//arkt/branding/BRANDING"
    proprietary_codecs = true
    ffmpeg_branding = "Chrome"

The two codec args build FFmpeg with the AAC and H.264 decoders and let the media stack use them (#806: Unity web
games ship their audio as AAC and fail without it). Both are needed: `ffmpeg_branding` compiles the decoders in,
`proprietary_codecs` adds them to the run-time allow lists. On macOS `proprietary_codecs` also turns on, among
other things, OpenH264 (a software H.264 encoder built from source, for WebRTC and the media library), HEVC decoding
through VideoToolbox and Chromium's HLS demuxer. Dolby audio (AC-3,
E-AC-3) and Dolby Vision stay off on macOS. The maintainer accepted shipping all of this on 2026-11-09
([decision](https://github.com/krystianslowik/arkt/issues/806#issuecomment-6745706444),
[addendum](https://github.com/krystianslowik/arkt/issues/806#issuecomment-6745750916)); patent licensing is the
maintainer's call. The args do not set `is_chrome_branded`.

Generate and confirm the branding and the codecs took (expect `branding_file_path = "//arkt/branding/BRANDING"`,
`proprietary_codecs = true`, `ffmpeg_branding = "Chrome"`):

    cd $CR && gn gen out/Arkt && gn args out/Arkt --list=branding_file_path --short
    gn args out/Arkt --list=proprietary_codecs --short && gn args out/Arkt --list=ffmpeg_branding --short

After building, `engine/tools/audio-decode` (a loopback `decodeAudioData` page, usage in its header) must exit `0` on
the bundle; `1` means a fixture did not decode, `2` that the page sent no usable result.

Before the build, and every hour while it runs: the Chromium disk needs at least 40 GB free; the internal disk (it
holds swap) needs at least 8 GiB free. Record the swap use each time. Below about 4 GiB free on `/`, stop the build by
its recorded PID and do not delete files to make room. A full build compiles about 75k objects and ends in one large,
memory-heavy link of `Arkt Framework`; while that link runs, keep the machine quiet (no other Chromium or Swift
builds). Budget 5-7 h on a quiet machine, up to 14 h under load; the output directory is 10-15 GB.

    df -h $CHROMIUM_ROOT | tail -1
    df -h / | tail -1
    sysctl vm.swapusage
    cd $CR && nice -n 15 autoninja -C out/Arkt chrome > $CHROMIUM_ROOT/build-arkt.log 2>&1 &
    echo $! > $CHROMIUM_ROOT/build-arkt.pid

Check the result with `tail -3 $CHROMIUM_ROOT/build-arkt.log` (expect `The build has finished successfully.`) and
`grep -c FAILED: $CHROMIUM_ROOT/build-arkt.log` (expect `0`). The build compiles whatever overlay and patches are in
`$CR` at the time, so the branch providing `arkt/branding/BRANDING` must stay checked out until it finishes.

Measured on this Mac (10 cores, 32 GB, 2026-10-24): 4 h 11 min, about 66k steps, 0 failed; `Arkt.app` 541 MB,
`out/Arkt` 7.6 GB; the framework link took under a minute. Swap, not CPU, is the limit: at `-j 6` swap use grew by
1.6 GB in 20 minutes, at `-j 4` it stayed flat. Swap use does not shrink afterwards, so pass `-j 4` to `autoninja`
when swap is already above about 6 GB. To pause or stop the build, signal the `siso ninja` process
(`ps -axo pid,command | grep '[s]iso ninja'`), not the shell PID from `$!`; `siso ps -C out/Arkt -n 1` (in
`third_party/siso/cipd/`) shows progress when the log is quiet. The result is ad-hoc (linker) signed and launches
as is; it must be re-signed after every rebuild before it goes into `/Applications` (W2).

### Icons (#74)

`branding_file_path` changes names only. The icons come from `branding_path_component`, a GN arg that stays
`chromium` (with `google_chrome` it would turn on Google-only paths). Verified on 156.0.8078.48:

| What | Upstream path (`$CR/`) | Used by |
|---|---|---|
| App icon, legacy | `chrome/app/theme/chromium/mac/app.icns` | `bundle_data("chrome_app_icon")` in `chrome/BUILD.gn`: `Arkt.app/Contents/Resources`, `Arkt Helper (Alerts).app`, `Arkt Helper (Aperitif Alerts).app` |
| App and document icon | `chrome/app/theme/chromium/mac/Assets.car` (`AppIcon`, `Icon`) | `bundle_data("chrome_asset_catalog")`, same three bundles |
| Product logo, scaled | `chrome/app/theme/default_{100,200}_percent/chromium/product_logo_{16,32}.png` | `IDR_PRODUCT_LOGO_16/32` in `theme_resources.grd` (`chrome_{100,200}_percent.pak`); the About page (`chrome://theme/current-channel-logo`); the 100% `product_logo_32.png` is also copied to the framework's `Resources` |
| Product logo, unscaled | `chrome/app/theme/chromium/product_logo_{16,24,64,128,256}.png` | `IDR_PRODUCT_LOGO_64/128/256` and `IDR_PRODUCT_LOGO_*_SHORTCUTS` in `chrome_unscaled_resources.grd` (`resources.pak`) |

- There is no `document.icns` on 156. Both `app-Info.plist` and `helper-alerts-Info.plist` set
  `CFBundleIconName = AppIcon` (macOS 11+ takes the icon from `Assets.car`, `app.icns` is the fallback), and the
  document types badge with `UTTypeIconBadgeName = Icon`, the `Icon` set in the same `Assets.car`.
- No GN-arg seam reaches `//arkt`: `branding_path_component` is joined at three depths (`chrome/app/theme/$c/`,
  `chrome/app/theme/default_*_percent/$c/`, `components/vector_icons/$c/`), so one value cannot point at the overlay,
  and a new value would need every file it names (password manager favicons, vector icons, ...). An `//arkt`
  `bundle_data` with the same output would collide with Chromium's.
- So patch 0017 does it: `chrome/BUILD.gn` takes `app.icns` and `Assets.car` from `//arkt/branding/mac/`, and the
  product logo PNGs above are replaced in place, at the same pixel sizes, from `arkt/branding/theme/`. `out/Spike`
  shares the overlay and the patches, so it shows the Arkt icons too.
- Left Chromium's: `components/vector_icons/chromium/product*.icon`, `chromium/product_logo.svg` and
  `product_logo_animation.svg`, `product_logo_name_22*.png` (the name in Chromium's type) and
  `product_logo_22_mono.png` (status tray).

The artwork is `macOS/mustard-on-white` (app) and `tile/mustard-on-white.svg` (logos and the document icon) from the
approved brand kit (#68). Rebuild the derived files (zsh; `$KIT` is the kit folder):

    B=$REPO/engine/arkt/branding; X=$B/mac/Assets.xcassets
    cp $KIT/macOS/mustard-on-white.icns $B/mac/app.icns
    iconutil -c iconset -o $TMPDIR/arkt.iconset $B/mac/app.icns && cp $TMPDIR/arkt.iconset/*.png $X/AppIcon.appiconset/
    for n in 16 24 32 64 128 256 512; do rsvg-convert -w $n -h $n $KIT/tile/mustard-on-white.svg -o $TMPDIR/tile_$n.png; done
    cp $TMPDIR/tile_256.png $X/Icon.iconset/icon_256x256.png; cp $TMPDIR/tile_512.png $X/Icon.iconset/icon_256x256@2x.png
    cp $TMPDIR/tile_16.png $B/theme/default_100_percent/product_logo_16.png
    cp $TMPDIR/tile_32.png $B/theme/default_100_percent/product_logo_32.png
    cp $TMPDIR/tile_32.png $B/theme/default_200_percent/product_logo_16.png
    cp $TMPDIR/tile_64.png $B/theme/default_200_percent/product_logo_32.png
    for n in 16 24 64 128 256; do cp $TMPDIR/tile_$n.png $B/theme/product_logo_$n.png; done
    xcrun actool --output-format=human-readable-text --notices --warnings --errors --platform=macosx \
      --target-device=mac --lightweight-asset-runtime-mode=enabled --app-icon=AppIcon \
      --minimum-deployment-target=13.0 --output-partial-info-plist=$TMPDIR/partial.plist --compile=$TMPDIR $X
    cp $TMPDIR/Assets.car $B/mac/Assets.car
    xcrun assetutil --info $B/mac/Assets.car | grep '"Name"' | sort -u   # AppIcon and Icon (plus packed assets) only

The `actool` flags are those of `tools/mac/icons/compile_car.py` without the Icon Composer (`.icon`) input and its
fallback flags; the deployment target is `mac_deployment_target` in `build/config/mac/mac_sdk.gni`. After changing
the logo PNGs, re-copy them into the tree on branch `arkt` and amend patch 0017 (Export).

Check a build (expect no output from the `cmp` lines):

    F="$REL/Arkt.app/Contents/Frameworks/Arkt Framework.framework/Versions/Current"
    for d in $REL/Arkt.app "$F/Helpers/Arkt Helper (Alerts).app" "$F/Helpers/Arkt Helper (Aperitif Alerts).app"; do
      cmp $CR/arkt/branding/mac/app.icns "$d/Contents/Resources/app.icns"
      cmp $CR/arkt/branding/mac/Assets.car "$d/Contents/Resources/Assets.car"; done
    cmp $CR/arkt/branding/theme/default_100_percent/product_logo_32.png "$F/Resources/product_logo_32.png"

## Sign and install (out/Arkt)

`out/Arkt` must be re-signed after every rebuild, incremental ones included (plan W2): a rebuild replaces the signed
binaries. Sign a copy, never `$REL` itself, so the build output stays as the linker left it. The identity is any
Apple Development (or Developer ID) certificate in the login keychain; pass its hash from
`security find-identity -v -p codesigning`. Never write the identity, team id or certificate hash into this repo.
Sign inside-out, with the entitlements files Chromium ships in `chrome/app/` and the hardened runtime on every
executable (as in `chrome/installer/mac/signing/parts.py`: JIT only for the Renderer and GPU helpers, the device and
personal-information entitlements only on the app):

    ID=<certificate hash>; ENT=$CR/chrome/app; STAGE=$CHROMIUM_ROOT/stage-w2
    mkdir -p $STAGE && ditto $REL/Arkt.app $STAGE/Arkt.app && cd $STAGE
    S=(codesign --force --timestamp=none --sign $ID)
    F="Arkt.app/Contents/Frameworks/Arkt Framework.framework/Versions/Current"
    for l in "$F"/Libraries/*.dylib; do $S "$l"; done
    for b in "$F"/Helpers/chrome_crashpad_handler "$F"/Helpers/app_mode_loader "$F"/Helpers/web_app_shortcut_copier; do
      [[ -e "$b" ]] && $S --options runtime "$b"; done
    for h in "$F"/Helpers/*.app; do case "$h" in
      *Renderer*) e="--entitlements $ENT/helper-renderer-entitlements.plist";;
      *GPU*) e="--entitlements $ENT/helper-gpu-entitlements.plist";; *) e="";; esac
      $S --options runtime ${=e} "$h"; done
    $S "Arkt.app/Contents/Frameworks/Arkt Framework.framework"
    $S --options runtime --entitlements $ENT/app-entitlements.plist Arkt.app
    codesign --verify --deep --strict --verbose=2 Arkt.app      # valid on disk, satisfies its Designated Requirement
    codesign -dv Arkt.app 2>&1 | grep -E '^(Identifier|CodeDirectory)'   # dev.arkt.Arkt, flags=0x10000(runtime)

List `"$F"/Helpers` first: every executable there must be covered (11 entries on 156: eight `Arkt Helper*.app`,
including the four `Aperitif` ones, plus the three tools above). `--timestamp=none` keeps signing offline; a
notarized build (#125) needs a secure timestamp and a Developer ID certificate instead.

Install (the internal disk holds swap; keep at least 4 GB free after the copy):

    df -h / | tail -1; sysctl vm.swapusage
    ls -d /Applications/Arkt.app 2>/dev/null && echo EXISTS   # replace only a bundle this project installed
    ditto $STAGE/Arkt.app /Applications/Arkt.app
    codesign --verify --deep --strict --verbose=2 /Applications/Arkt.app
    spctl --assess --type execute -vv /Applications/Arkt.app   # "rejected" until the build is notarized (#125)

To replace an older install, move it aside first (keep it for rollback until the new one passes the smoke), then
`ditto` the new one in. Smoke from `/Applications` with a fresh profile and the launch flags above: plan W2 Step 3.

## Embedding in the app (Engine configuration on out/Arkt)

The shell app (`app/ArktShell`, configuration `Engine`) loads the engine framework from its own
`Contents/Frameworks` and calls `ChromeMain` (week-3 plan, Decision 1). On `out/Arkt` the framework is
self-contained: no component dylibs next to the bundle, so the app can be copied anywhere. Layout:

    ArktShell.app/Contents/
      MacOS/ArktShell                       Swift app (arm64); dlopens the framework, never links it
      Frameworks/Arkt Framework.framework/  copied unchanged from $REL/Arkt.app by the Engine build phase
        Versions/<version>/Libraries/       libaperitif, libvk_swiftshader, libvulkan (+ data files)
        Versions/<version>/Helpers/         8 Arkt Helper*.app, chrome_crashpad_handler, app_mode_loader,
                                            web_app_shortcut_copier (11 entries on 156)
      Resources/GRDB_GRDB.bundle            resources only, no code
      Info.plist                            ArktEngineFrameworkName, ArktEngineFrameworkVersion, CrProductDirName

Build the app against the release framework without editing `Local.xcconfig` (it may point at `out/Spike` for
development), into a folder on the Chromium disk. Generate the Xcode project first: it is not committed, and
an older one misses files added since, which can break the build:

    cd $REPO/app/ArktShell && xcodegen generate
    cd $REPO/app/ArktShell && xcodebuild -scheme ArktShell -configuration Engine \
      ARKT_ENGINE_APP=$REL/Arkt.app CONFIGURATION_BUILD_DIR=$CHROMIUM_ROOT/embed-rel \
      -derivedDataPath $CHROMIUM_ROOT/arkt-shell-dd/embed-rel build

Expect `Engine framework copied: Arkt Framework.framework <version>` in the log and `ArktEngineFrameworkName = Arkt
Framework` in the app's Info.plist. Xcode signs only the app (ad hoc); the framework keeps the linker's signature
until the steps below.

**Sign** a copy, inside-out, with one identity, taking each part's options and entitlements from
`chrome/installer/mac/signing/parts.py`. The helpers' sandbox profiles are not touched.

| Part | `--options` | `--entitlements` (`$CR/chrome/app/`) |
|---|---|---|
| `Libraries/*.dylib` | none | none |
| `chrome_crashpad_handler`, `app_mode_loader`, `web_app_shortcut_copier` | `restrict,library,kill,runtime` | none |
| `Arkt Helper.app`, `(Alerts)`, `(Aperitif)`, `(Aperitif Alerts)` | `restrict,library,kill,runtime` | none |
| `(Renderer)`, `(Aperitif Renderer)` | `restrict,kill,runtime` | `helper-renderer-entitlements.plist` (JIT) |
| `(GPU)`, `(Aperitif GPU)` | `restrict,kill,runtime` | `helper-gpu-entitlements.plist` (JIT) |
| `Arkt Framework.framework` | none | none |
| `ArktShell.app` (last) | `restrict,library,kill,runtime` | `app-entitlements.plist` |

    ID=<certificate hash>; ENT=$CR/chrome/app; STAGE=$CHROMIUM_ROOT/stage-embed
    rm -rf $STAGE && mkdir -p $STAGE && ditto $CHROMIUM_ROOT/embed-rel/ArktShell.app $STAGE/ArktShell.app && cd $STAGE
    S=(codesign --force --timestamp=none --sign $ID)
    FULL=restrict,library,kill,runtime; JIT=restrict,kill,runtime
    FW="ArktShell.app/Contents/Frameworks/Arkt Framework.framework"; F="$FW/Versions/Current"
    for l in "$F"/Libraries/*.dylib; do $S "$l"; done
    for t in chrome_crashpad_handler app_mode_loader web_app_shortcut_copier; do $S --options $FULL "$F/Helpers/$t"; done
    for h in "$F"/Helpers/*.app; do case "$h" in
      *Renderer*) $S --options $JIT --entitlements $ENT/helper-renderer-entitlements.plist "$h";;
      *GPU*) $S --options $JIT --entitlements $ENT/helper-gpu-entitlements.plist "$h";;
      *) $S --options $FULL "$h";; esac; done
    $S "$FW"
    $S --options $FULL --entitlements $ENT/app-entitlements.plist ArktShell.app
    codesign --verify --deep --strict --verbose=2 ArktShell.app
    codesign -dv ArktShell.app 2>&1 | grep -E '^(Identifier|CodeDirectory)'  # flags=0x12a00(kill,restrict,library-validation,runtime)

Library validation on the app is why everything inside must carry the same team id: the app `dlopen`s the
framework, and an ad-hoc or foreign-signed part fails to load. Signing the app drops Xcode's `get-task-allow`, so
`sample` and debuggers no longer attach to the browser process.

A Distribution build (`Arkt.app` in place of `ArktShell.app` above) also contains `Sparkle.framework` (#126), which needs
the same identity: its two helper programs first, then the framework, all before the line that signs the app:

    SP=Arkt.app/Contents/Frameworks/Sparkle.framework
    for p in Autoupdate Updater.app; do $S --options runtime $SP/Versions/B/$p; done
    $S --options runtime $SP

This is the order in [Sparkle's documentation](https://sparkle-project.org/documentation/sandboxing/#code-signing),
without the XPC services, which the build removes. Do not use `--deep` to sign. A Developer ID build for notarization
(#125) needs a secure timestamp on every part, so `--timestamp` instead of `--timestamp=none` in `S`. Not tried yet.

**Install for testing on the internal disk**, never into `/Applications` over a bundle someone else installed, and
not on the Chromium disk (a launch from a removable volume shows the removable-volume prompt):

    mkdir -p ~/Applications/ArktTest && ditto $STAGE/ArktShell.app ~/Applications/ArktTest/ArktShell.app
    codesign --verify --deep --strict --verbose=2 ~/Applications/ArktTest/ArktShell.app

**Launch** the executable directly, with the launch flags above, a profile under
`~/Library/Application Support/ArktTest`, and the `ARKT_*` overrides so the shell's own data, Arc folder and
defaults stay away from the real ones (the bundle id is the product's, `dev.arkt.Arkt`, unless the build overrides it):

    T=~/Library/Application\ Support/ArktTest/<run>
    ARKT_DATA_DIR=$T/shell ARKT_ARC_DIR=$T/arc ARKT_DEFAULTS_SUITE=arkt-test-<run> \
      ~/Applications/ArktTest/ArktShell.app/Contents/MacOS/ArktShell --user-data-dir=$T/profile \
      --use-mock-keychain --no-first-run --no-default-browser-check --enable-logging=stderr &

Add `--enable-sandbox-logging` to see seatbelt denials in the unified log (Chromium's profiles do not log them
otherwise), and use `/usr/bin/log`, not zsh's `log` builtin:
`/usr/bin/log show --start '<launch time>' --style compact --predicate 'sender == "Sandbox"' | grep -i arkt`.

Ids in this bundle: see "Product identity" below.

## Alpha release

How a maintainer cuts an alpha build (the first was v0.1.0-alpha.1, "First light", #481). Releases are named for
times of day: First light is Alpha 1, Sunrise the later alphas, Morning the beta, Daylight 1.0. On GitHub the release
title is the name and the tag carries the version; arkt.dev reads both, shows the first seven `- **Lead** rest`
bullets of the notes and offers the first `.dmg` asset. An alpha is an unsigned, ad-hoc signed DMG on a GitHub
pre-release (window design: `design/install-dmg/`, #983). There is no Developer ID signing and no notarization
(#125), and no update feed (#126). Nothing here is scripted: run the steps in order, in zsh, with the variables from
the top of this file (`$REPO`, `$CHROMIUM_ROOT`, `$CR`, `$PIN`). The release is the maintainer's to publish; do not
run steps 5 and 6 without that go-ahead.

    export REL=$CR/out/Arkt
    export VERSION=0.1.0-alpha.2                   # the version to release
    export RELEASE_NAME="Sunrise"                  # the release title on GitHub
    export OUT=$CHROMIUM_ROOT/release-$VERSION     # build and staging folder, outside the repo

### Before the build: raise the build number

`CFBundleVersion` in `app/ArktShell/project.yml` is the app's build number. Raise it by one for every release, in a pull
request that merges before step 1: 0.1.0-alpha.1 was build 1, so 0.1.0-alpha.2 is build 2. `CFBundleShortVersionString`
stays `0.1.0` for the 0.1.0 alphas, so the build number is all that tells two of them apart in About Arkt and in crash
reports. Updates (#126) compare only this number too: an app never gets a release whose build number is not higher than
its own ([Sparkle, "Publish your appcast"](https://sparkle-project.org/documentation/#5-publish-your-appcast)).

### Before the first build with updates: back up the key

Only for a release with an update key (#126); without `ARKT_UPDATE_FEED` and `ARKT_UPDATE_PUBLIC_KEY` skip this. Arkt
accepts an update only with a signature of this one EdDSA key. An Apple signature does not replace it, and a lost key
cannot be changed by an update: everyone would have to install Arkt again by hand. So before the first build that has
the public half, keep a copy of the private half offline, and check that the copy signs a test file that the public half
verifies. Sparkle keeps the private half only in the login keychain of the Mac that made it; its documentation says how
to [export it](https://sparkle-project.org/documentation/#eddsa-ed25519-signatures). The key rotation described there
does not work for Arkt, whose build settings turn it off. Never put the private half in the repo, in CI or on the feed's
host.

### 1. Freeze the overlay and build the engine

Check out the commit to release in `$REPO`, record it, and check that it is on `main`. Step 5 puts the tag on it, also
when `main` has moved on:

    mkdir -p $OUT
    git -C $REPO rev-parse HEAD | tee $OUT/commit
    git -C $REPO status --short                                 # nothing: the build is exactly this commit
    git -C $REPO fetch origin
    git -C $REPO merge-base --is-ancestor $(cat $OUT/commit) origin/main && echo "on main"

Leave that commit checked out in `$REPO` until the build ends: the build compiles whatever
overlay and patches are in `$CR`. Do not edit `engine/` or run Apply, Export or a rebase meanwhile. `$REPO` must be
the worktree that the overlay link points at: `readlink $CR/arkt` prints `$REPO/engine/arkt`, otherwise the build
compiles another checkout's overlay. Run the disk and swap checks of "Release build (out/Arkt)" first (swap was
12.8 of 14.3 GiB used on the dry run before the build started; record it), then the release build, with its PID
recorded so it can be stopped:

    cd $CR && gn gen out/Arkt
    cd $CR && nice -n 15 autoninja -C out/Arkt chrome > $CHROMIUM_ROOT/build-arkt.log 2>&1 &
    echo $! > $CHROMIUM_ROOT/build-arkt.pid

The build is incremental: with an up-to-date `out/Arkt` and one new patch it took 94 s (a clean build takes the hours
listed in "Release build (out/Arkt)"). Wait for it to end before running the checks below.

Check the result:

    tail -3 $CHROMIUM_ROOT/build-arkt.log                       # The build has finished successfully.
    grep -c FAILED: $CHROMIUM_ROOT/build-arkt.log               # 0
    wc -l < $REPO/engine/patches/chromium/.patches              # N
    git -C $CR rev-list --count $PIN..arkt                      # N again: every exported patch is in the build

The two counts must match, and the build must report 0 `FAILED:` lines. If they differ, the checkout is not the
overlay in the repo: run Export (or Apply) and rebuild.

### 2. Build the Distribution app

Generate the Xcode project (it is not committed), then build the `Distribution` configuration against the engine
app, into a folder outside the repo (see "Embedding in the app" for what the configuration contains). It also needs
`Sparkle-for-Swift-Package-Manager.zip` from the
[Sparkle 2.11.1 release](https://github.com/sparkle-project/Sparkle/releases/tag/2.11.1), as `ARKT_SPARKLE_ARCHIVE` on
the command line or in `Local.xcconfig`. The build stops without it, or if it is any other file:

    export SPARKLE=<path to Sparkle-for-Swift-Package-Manager.zip>
    mkdir -p $OUT
    cd $REPO/app/ArktShell && xcodegen generate
    cd $REPO && xcodebuild -project app/ArktShell/ArktShell.xcodeproj -scheme ArktShell -configuration Distribution \
      ARKT_ENGINE_APP=$REL/Arkt.app ARKT_SPARKLE_ARCHIVE=$SPARKLE \
      CONFIGURATION_BUILD_DIR=$OUT/build -derivedDataPath $OUT/dd build

Expect `BUILD SUCCEEDED` and `Engine framework copied: Arkt Framework.framework <version>` in the log (a
"CoreSimulator is out of date" line from `xcodebuild` is harmless). The product is `$OUT/build/Arkt.app` (executable
`Arkt`, bundle id `dev.arkt.Arkt`). Xcode signs only the app, ad hoc. Check that it has the new build number and was
built from the recorded commit:

    /usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' $OUT/build/Arkt.app/Contents/Info.plist
    [[ $(git -C $REPO rev-parse HEAD) == $(cat $OUT/commit) ]] && echo "same commit"

Without `ARKT_UPDATE_FEED` and `ARKT_UPDATE_PUBLIC_KEY` (`app/ArktShell/Distribution.xcconfig`) the app has no updater:
no menu item, no Settings group, no request. Only one of the two stops the build.

Compare the update key and the feed address in both property lists of the finished app with the ones you expect. A
leftover value in `Local.xcconfig` wins without a word, and each shipped version keeps its own (#126). Type the expected
values from the key's backup note, do not copy them from the build settings:

    EXPECTED_FEED=none EXPECTED_KEY=none           # both none: a release without updates
    C=$OUT/build/Arkt.app/Contents
    for p in $C/Info.plist $C/Resources/UpdateFeed.bundle/Contents/Info.plist; do
      feed=$(plutil -extract SUFeedURL raw $p 2>/dev/null) || feed=none
      key=$(plutil -extract SUPublicEDKey raw $p 2>/dev/null) || key=none
      [[ $feed == "$EXPECTED_FEED" && $key == "$EXPECTED_KEY" ]] && echo "ok: $p" || echo "WRONG: $p: $feed $key"
    done

Two `ok` lines, or do not release.

**Compare the async frame sizes (#1121).** This must pass before the release is published. Swift can link the code of an
async function with a frame size from another copy that is too small; the function then writes over the memory next to
it. Run the check on the machine that built the app, while the object files in `$OUT/dd` are still there and before
anything strips the app. Save `frame_sizes.py` from
[this comment](https://github.com/krystianslowik/arkt/issues/1121#issuecomment-8020702434) to `$OUT`, read it, then:

    lipo -archs $OUT/build/Arkt.app/Contents/MacOS/Arkt
    lipo $OUT/build/Arkt.app/Contents/MacOS/Arkt -thin arm64 -output $OUT/Arkt-arm64
    find $OUT/dd/Build/Intermediates.noindex -path '*/Objects-normal/arm64/*.o' > $OUT/objects.txt
    grep -c Persistence $OUT/objects.txt; grep -c CoreBridge $OUT/objects.txt       # neither may be 0
    python3 $OUT/frame_sizes.py $OUT/Arkt-arm64 $OUT/objects.txt > $OUT/frame-sizes.txt; echo "exit $?"
    tail -12 $OUT/frame-sizes.txt

If the first line prints only `arm64`, skip the second and give the script the app's own program. The script splits
lines at spaces, so `$OUT` must not contain any.

The check passes only if the last line is `PASS` and the exit code is 0. The script always looks for the async closures
of eight functions, among them the default `sleep` of `ArchiveCoordinator` and of `SidebarAutosaver`, so an empty list
fails. The lines before the last one must say `FOUND 8 of 8 expected functions` and `RESULT: 0 async functions with a
frame that is too small`. Anything else stops the release: add `frame-sizes.txt` to #1121.

The separate `$OUT/dd` is only there so that the list holds the object files of this build and no older ones. Delete it
once the check has passed.

The script has not been tried on the app itself yet, only on the release libraries and the test programs. Try it on the
first Distribution build, before the build that is released. If that run ends with `FAIL: 0 too small, ...`, look at the
object list and the script first, not at the code.

On a machine that has a development build, this build registers `$OUT/build/Arkt.app` and its helpers with
LaunchServices under the product bundle id. When you delete `$OUT/build` and `$OUT/stage` (after step 4), unregister
them first, so a stale `dev.arkt.Arkt` entry cannot take over link opens: run
`lsregister -u $OUT/build/Arkt.app` (`lsregister` is
`/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister`) and check
`lsregister -dump | grep -c "path:.*$OUT"` prints `0`, unregistering any remaining helper path the same way.

### 3. Ad-hoc sign a copy

Sign a copy, inside-out, in the order of "Embedding in the app": libraries, tools, helpers, framework, app. The
identity is `-` (ad hoc). Pass no `--options runtime` and no entitlements: an ad-hoc bundle has no team id, so the
hardened runtime's library validation would refuse to load the framework, and the entitlements only mean something
under a real identity. `Sparkle.framework` needs nothing here: the build has signed it ad hoc.

    rm -rf $OUT/stage && mkdir -p $OUT/stage && ditto $OUT/build/Arkt.app $OUT/stage/Arkt.app && cd $OUT/stage
    S=(codesign --force --timestamp=none --sign -)
    FW="Arkt.app/Contents/Frameworks/Arkt Framework.framework"; F="$FW/Versions/Current"
    for l in "$F"/Libraries/*.dylib; do $S "$l"; done
    for t in chrome_crashpad_handler app_mode_loader web_app_shortcut_copier; do $S "$F/Helpers/$t"; done
    for h in "$F"/Helpers/*.app; do $S "$h"; done
    $S "$FW"
    $S Arkt.app
    codesign --verify --deep --strict --verbose=2 Arkt.app      # valid on disk, satisfies its Designated Requirement
    codesign -dv Arkt.app 2>&1 | grep -E '^(Identifier|Signature|CodeDirectory)'   # dev.arkt.Arkt, Signature=adhoc

List `"$F"/Helpers` first: every executable there must be covered (11 entries on 156). Expect `Signature=adhoc` and
no `runtime` in the flags. `spctl --assess` reports `rejected`; that is expected for this build.

### 4. Package the DMG

The DMG window follows `design/install-dmg/README.md`: the porcelain background, `Arkt.app` and an Applications
alias at 128 pt, and the app icon as the volume icon. This step needs a logged-in desktop session (Finder lays out the
window, so it cannot run over SSH or in CI) and the Xcode Command Line Tools (`SetFile`, `GetFileInfo`). The command
blocks carry no comments, so they paste into an interactive zsh as they are.

Start from a clean folder and no mounted `Arkt` volume, so a rerun cannot reuse old files (a second `ln -s` would
write into `/Applications`) and the image mounts at `/Volumes/Arkt`, not `/Volumes/Arkt 1`:

    D=${REPO:?}/design/install-dmg; W=${OUT:?}/dmg
    [[ -e /Volumes/Arkt ]] && hdiutil detach /Volumes/Arkt
    rm -rf $W && mkdir -p $W/src/.background

Stage the contents (`ditto` keeps the bundle's symlinks and metadata), build the volume icon from the app icon set,
and mount a writable image. `iconutil` warns about the set's `Contents.json`; the warning is harmless:

    ditto $OUT/stage/Arkt.app $W/src/Arkt.app && ln -s /Applications $W/src/Applications
    tiffutil -cathidpicheck $D/background.png $D/background@2x.png -out $W/src/.background/background.tiff
    cp -R $REPO/app/ArktShell/App/Assets.xcassets/AppIcon.appiconset $W/AppIcon.iconset
    iconutil -c icns $W/AppIcon.iconset -o $W/src/.VolumeIcon.icns
    hdiutil create -srcfolder $W/src -volname Arkt -fs HFS+ -format UDRW -size 800m $W/rw.dmg
    hdiutil attach -readwrite -noverify -noautoopen $W/rw.dmg

The last line must print `/Volumes/Arkt`. Lay out the window with Finder (macOS asks once to let the terminal control
Finder). The bounds are the 660 x 420 pt content plus the 32 pt title bar; positions are icon centers from the
content's top-left. Finder applies the view only after the window is closed and opened again:

    osascript -e 'tell application "Finder" to tell disk "Arkt"' -e 'open' \
      -e 'set current view of container window to icon view' \
      -e 'set toolbar visible of container window to false' -e 'set statusbar visible of container window to false' \
      -e 'set bounds of container window to {200, 120, 860, 572}' \
      -e 'set o to icon view options of container window' -e 'set arrangement of o to not arranged' \
      -e 'set icon size of o to 128' -e 'set text size of o to 12' \
      -e 'set background picture of o to file ".background:background.tiff"' \
      -e 'set position of item "Arkt.app" of container window to {200, 262}' \
      -e 'set position of item "Applications" of container window to {460, 262}' \
      -e 'close container window' -e 'open' -e 'delay 2' -e 'close container window' -e 'end tell'

Finder can drop `.VolumeIcon.icns` while it writes the layout, so copy it again and set the volume's custom-icon
flag. `GetFileInfo` must print a capital `C`. Then detach (if Finder still holds the volume, `hdiutil detach -force
/Volumes/Arkt`), compress, verify and record the checksum:

    cp $W/src/.VolumeIcon.icns /Volumes/Arkt/ && SetFile -a C /Volumes/Arkt
    GetFileInfo -a /Volumes/Arkt
    sync && hdiutil detach /Volumes/Arkt
    hdiutil convert $W/rw.dmg -format UDZO -imagekey zlib-level=9 -o $OUT/Arkt-$VERSION-arm64.dmg
    cd $OUT && hdiutil verify Arkt-$VERSION-arm64.dmg
    shasum -a 256 Arkt-$VERSION-arm64.dmg | tee Arkt-$VERSION-arm64.dmg.sha256
    ls -l Arkt-$VERSION-arm64.dmg

The DMG is about 198 MB on 156. Check it: open the DMG from Finder. The window shows the hero line, both icons at
128 pt with readable labels and the hint at the bottom right, and the mounted volume shows the Arkt icon. Finder
picks the label color from the background picture, so the labels stay dark on porcelain in dark mode too (checked on a
mounted DMG on macOS 26). `codesign --verify --deep --strict /Volumes/Arkt/Arkt.app` passes. A Finder set to show the
path bar covers the hint; that is a per-user setting.

### 5. Draft the release and smoke test the asset

Write the notes from `docs/release/$VERSION.md`: copy it to a file outside the repo, drop the draft line at the top
and put the checksum in. Keep the highlights as the only `- **Lead** rest` bullets, seven at most, because arkt.dev
turns exactly those into its release cards. Create a draft pre-release; a draft is not visible to the public:

    gh release create v$VERSION --draft --prerelease --target $(cat $OUT/commit) \
      --title "$RELEASE_NAME" --notes-file <notes file> \
      $OUT/Arkt-$VERSION-arm64.dmg $OUT/Arkt-$VERSION-arm64.dmg.sha256

Smoke test the downloaded asset, not the local build, on a fresh macOS user account (System Settings > Users &
Groups, a standard user with no Arkt data). Download the DMG from the draft release in Safari, so the file carries the
quarantine flag a user's download carries. Then, as that user:

    cd ~/Downloads && shasum -a 256 Arkt-$VERSION-arm64.dmg
    open Arkt-$VERSION-arm64.dmg

The checksum must equal the `.sha256` file. Drag Arkt to Applications in the DMG's window.

Open it as described in the release notes ("How to open it"). What to expect on 156 (dry run, quarantine flag set with
`xattr -w com.apple.quarantine "0081;$(printf %x $(date +%s));Safari;"`): `spctl -a -vv Arkt.app` prints `rejected`,
and launching the executable directly shows the "Arkt Not Opened" dialog ("Apple could not verify ...") with the
buttons Move to Trash and Done. Choose Done, never Move to Trash. The process sits at `_dyld_start` with no window
until the dialog is answered, and the dialog stays on screen after you kill that process, so do not start a second
launch before dismissing it. Do not dry-run this on the maintainer's own login: use the fresh user above. Run the
checklist below. If any item fails, delete the
draft (`gh release delete v$VERSION --yes --cleanup-tag`), fix the cause and start again from step 1 or 2.

### 6. Publish

Only after the whole checklist passes and the maintainer agrees:

    gh release edit v$VERSION --draft=false

Then check the Releases page shows the asset, the checksum and the pre-release label, and download the published
asset once more to confirm the checksum.

### A launch that waits at `_dyld_start` (#481)

Direct launch of a quarantined copy parks the process behind Gatekeeper's "Arkt Not Opened" prompt. It is not the
signing, the framework, the Keychain or the first-launch scan. Seen on the dry run (macOS 27, ad-hoc build, scratch
`CFFIXED_USER_HOME`):

- `sample <pid>` shows the main thread in `_dyld_start`, a 96 KB footprint, 0 % CPU, no window and no helper
  processes. CoreServicesUIAgent logs `present code-evaluation prompt` about 10 s after the launch. After 5 minutes
  the process was still waiting.
- Killing the process does not clear the prompt, and neither does `xattr -dr com.apple.quarantine`: a second launch
  of the same bundle, flag removed, waited the same way (0 CPU, no window, `_dyld_start`) for as long as it was
  watched. A fresh `ditto` copy at another path launched in 8 s while the first prompt was still on screen.
- Signing is not involved. Step 3 (inside-out, ad hoc) and a one-shot `codesign --deep --sign -` both launch to a
  window in 8 s, as does a copy with a signature macOS has never seen (no 110 s scan). `--options runtime` on an
  ad-hoc app fails at once with `dlopen failed` (library validation), and an unsigned app is killed at launch, so
  neither looks like a hang.

To get out, answer the prompt (Done) or make a fresh copy. To test an app after Open Anyway without that prompt,
set and clear the flag on a fresh copy before its first launch, then launch the executable by path:

    ditto Arkt.app copy/Arkt.app
    xattr -w com.apple.quarantine "0081;$(printf %x $(date +%s));Safari;" copy/Arkt.app
    xattr -dr com.apple.quarantine copy/Arkt.app
    CFFIXED_USER_HOME=$(mktemp -d) copy/Arkt.app/Contents/MacOS/Arkt --use-mock-keychain & echo $!

The window comes up in about 8 s. Kill that PID and delete the copy and the scratch home afterwards.

### Smoke checklist

Run it on the fresh user, from `/Applications/Arkt.app`, on Apple silicon with macOS 15 or later.

- [ ] Onboarding completes and lands in a window with a sidebar.
- [ ] After that first setup, without the Chrome Web Store option, https://arkt.dev is the only tab, with the command
      bar open over it; typing goes into the bar.
- [ ] Browsing works; a YouTube video plays with sound.
- [ ] Google sign-in completes.
- [ ] A Chrome Web Store extension installs and runs.
- [ ] Cmd-T, Cmd-L, Cmd-N and Cmd-F each do their job.
- [ ] In Settings > Shortcuts, change and then clear the keys of Reload This Page and Archive Tab. The new key works;
      the old Cmd-R and Cmd-W no longer reload the page or close the tab. Reset All Shortcuts brings them back.
- [ ] Three Spaces exist and a trackpad swipe moves between them.
- [ ] Quit and relaunch restores the Spaces and tabs.
- [ ] Cmd-W closes a tab and reopening it brings it back.
- [ ] Camera, microphone and location each show their permission prompt (try a page that requests them).
- [ ] After Make Default, a link opened from another app opens in Arkt.
- [ ] Peek opens and dismisses.
- [ ] Little Arkt opens and dismisses.
- [ ] Full screen enters and leaves cleanly.
- [ ] The window moves between a 1x and a 2x display without a blurry or blank frame.
- [ ] `chrome://credits` loads.
- [ ] No seatbelt denials for Arkt in the log. Launch once from Terminal with `--enable-sandbox-logging` (see
      "Embedding in the app"):
      `/Applications/Arkt.app/Contents/MacOS/Arkt --enable-sandbox-logging`, run the items above, then
      `/usr/bin/log show --last 30m --style compact --predicate 'sender == "Sandbox"' | grep -i arkt` prints nothing.

## Product identity (#128)

One prefix, `dev.arkt.*` (#73), for everything a user's machine binds to: app `dev.arkt.Arkt` (`PRODUCT_BUNDLE_IDENTIFIER`,
shown as "Arkt"), framework `dev.arkt.Arkt.framework`, helpers `dev.arkt.Arkt.helper` (Helper, GPU, Aperitif, Aperitif
GPU), `dev.arkt.Arkt.helper.renderer` (Renderer, Aperitif Renderer) and
`dev.arkt.Arkt.framework.AlertNotificationService` (Alerts, Aperitif Alerts). The framework and helper ids come from
`MAC_BUNDLE_ID` in `arkt/branding/BRANDING`, which must equal the app id (`ProductIdentityTests` pins it). The Mach
rendezvous service follows the outer app: `<app id>.MachPortRendezvousServer.<browser pid>`.

Data folders, all under `~/Library/Application Support`:

| Folder | Holds | Set by |
|---|---|---|
| `Arkt` | the shell's database, backups, favicons | `DatabaseLocation.productFolderName` |
| `Arkt/Engine` | the product engine's default user-data-dir | `CrProductDirName` in the app's Info.plist |
| `Arkt Dev Engine` | the development engine's default user-data-dir | the same key, from `Engine.xcconfig` |

`CrProductDirName` is written by the embed build phase from the build setting `ARKT_PRODUCT_DIR_NAME`
(`app/ArktShell/Engine.xcconfig`, default `Arkt Dev Engine`, so a development build never shares a profile with the
product). The Distribution configuration (#334) sets the product value, `ARKT_PRODUCT_DIR_NAME=Arkt/Engine`, in
`app/ArktShell/Distribution.xcconfig`.

Distribution is the shipped app: the Engine configuration's engine-backed shell, optimized (`-O`, whole module), named
`Arkt.app`, without the test-only code. It does not link `EngineAPITestSupport` (so the contract runner and its
loopback server are not in the binary), compiles the `ARKT_*` overrides and the `--arkt-engine-contract` switch out
(`ArktEnvironmentOverrides` is `NO`; the stand-in shell and its probes go with them), and writes `CrProductDirName` = `Arkt/Engine`. Build it like the Engine
configuration, against the self-contained engine app:

    cd $REPO/app/ArktShell && xcodegen generate
    cd $REPO/app/ArktShell && xcodebuild -scheme ArktShell -configuration Distribution \
      ARKT_ENGINE_APP=$REL/Arkt.app ARKT_SPARKLE_ARCHIVE=<Sparkle archive, see "Alpha release", step 2> \
      CONFIGURATION_BUILD_DIR=<output dir> build

The result is `Arkt.app` with the engine framework and Sparkle embedded. Signing and the hardened-runtime check (#125)
follow the steps above and are not part of the configuration yet.

The key is a seam (Chromium's `chrome_paths_mac.mm` reads it from the outer bundle; its fallback is `Chromium`), so there
is no patch. The keychain item stays "Arkt Safe Storage" (patch 0003); the existing "Chromium Safe Storage" item is
the maintainer's and is never touched (#20).
