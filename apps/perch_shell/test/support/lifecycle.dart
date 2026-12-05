import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// Lifecycle changes through the transitions the framework allows (newer
/// Flutter versions assert on a jump such as paused -> resumed once a
/// Navigator is in the tree): resumed -> inactive -> hidden -> paused and
/// back. `hidden` does not exist on older Flutter versions and is skipped
/// there.
AppLifecycleState? get _hidden {
  for (final state in AppLifecycleState.values) {
    if (state.name == 'hidden') return state;
  }
  return null;
}

void _walkToResumed(WidgetsBinding binding) {
  final state = binding.lifecycleState;
  if (state == null || state == AppLifecycleState.resumed) return;
  if (state == AppLifecycleState.paused && _hidden != null) {
    binding.handleAppLifecycleStateChanged(_hidden!);
  }
  if (state != AppLifecycleState.inactive) {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
  }
  binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
}

/// The app goes to the background. The binding keeps its state from one test
/// to the next, so the test always ends resumed.
Future<void> pauseApp(WidgetTester tester) async {
  final binding = tester.binding;
  addTearDown(() => _walkToResumed(binding));
  binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
  if (_hidden != null) binding.handleAppLifecycleStateChanged(_hidden!);
  binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
  await tester.pump();
}

/// The app comes back.
Future<void> resumeApp(WidgetTester tester) async {
  _walkToResumed(tester.binding);
  await tester.pump();
}
