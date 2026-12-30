# Restart to update: the one question

The question the update banner asks before Restart while downloads are running (#722). The picked direction is A: the
question with the number of downloads. Return and Escape both cancel.

The text stays as it was when the question opened, also when downloads finish meanwhile; Restart then just restarts.
It goes without an answer when the update notice or its window goes.

## More than downloads (#126)

Restart, in the banner and in Settings > General > Updates, also asks when private windows with a page would close or a
site uses the camera, the microphone or a shared screen. It is still one question:

| What would be lost | Title | Text |
|---|---|---|
| Private windows only | Close 2 Incognito windows and restart? | Arkt restarts to install the update. Their tabs don't come back. |
| One site only | Stop the camera and restart? | Arkt restarts to install the update. meet.example.com is using your camera and microphone. |
| Several things | Restart Arkt now? | Arkt restarts to install the update. This will stop: (a list, one line each) |
| Several, and changes cannot be saved | Your latest changes aren't saved. Restart anyway? | This will also stop: (the same list) |

## Not picked

Not picked: B (the files listed) and C (an answer that waits).

Open [`prototype.html`](prototype.html) in a browser; states by hash, `#<state>[&dark][&shot]`. All file names are
invented.

| | A. Question with the number | B. With the files listed | C. With an answer that waits |
|---|---|---|---|
| Title | Stop 3 downloads and restart? | Stop 3 downloads and restart? | 3 downloads haven't finished |
| Text | Arkt restarts to install the update. Downloads that haven't finished will stop. | These downloads stop when Arkt restarts to update. | Arkt can restart when they are done, or stop them and restart now. |
| Buttons | Cancel, Restart | Cancel, Restart | Cancel, Restart Now, Restart When Done |
| Return | Cancel | Cancel | Restart When Done |
| Escape | Cancel | Cancel | Cancel |

`screens/<state>-<light|dark>.png` are 2x: one, three and 13 downloads (`worst` is the smallest window), a long file
name in B, and the waiting banner in C.
