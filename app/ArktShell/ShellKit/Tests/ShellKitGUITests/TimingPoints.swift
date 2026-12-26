import QuartzCore

extension CAMediaTimingFunction {
  /// The curve's two control points as four numbers. Two functions with the same ones are not equal by `==`.
  var points: [Float] {
    [1, 2].flatMap { index in
      var point: [Float] = [0, 0]
      getControlPoint(at: index, values: &point)
      return point
    }
  }
}
