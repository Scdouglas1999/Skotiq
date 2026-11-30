enum BinningMode { one, two, three, four }

extension BinningModeExtension on BinningMode {
  /// Pixels combined along each axis.
  int get factor => index + 1;

  String get label {
    switch (this) {
      case BinningMode.one:
        return '1x1';
      case BinningMode.two:
        return '2x2';
      case BinningMode.three:
        return '3x3';
      case BinningMode.four:
        return '4x4';
    }
  }
}
