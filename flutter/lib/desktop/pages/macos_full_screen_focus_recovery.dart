class MacOSFullScreenFocusRecovery {
  static const int maxRetries = 3;

  int _generation = 0;
  int? _pendingGeneration;
  int _retryCount = 0;

  int? get pendingGeneration => _pendingGeneration;
  int get retryCount => _retryCount;

  int queue() {
    _generation += 1;
    _pendingGeneration = _generation;
    _retryCount = 0;
    return _generation;
  }

  void cancel() {
    _pendingGeneration = null;
    _retryCount = 0;
  }

  bool isCurrent(int generation) => _pendingGeneration == generation;

  bool retry(int generation) {
    if (!isCurrent(generation)) return false;
    if (_retryCount >= maxRetries) {
      cancel();
      return false;
    }
    _retryCount += 1;
    return true;
  }

  bool consume(int generation) {
    if (!isCurrent(generation)) return false;
    _pendingGeneration = null;
    _retryCount = 0;
    return true;
  }
}
