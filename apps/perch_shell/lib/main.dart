import 'package:flutter/widgets.dart';

void main() {
  runApp(const PerchPlaceholder());
}

/// Placeholder root widget; the real UI replaces this in a later chunk.
class PerchPlaceholder extends StatelessWidget {
  const PerchPlaceholder({super.key});

  @override
  Widget build(BuildContext context) {
    return const Directionality(
      textDirection: TextDirection.ltr,
      child: Center(child: Text('Perch')),
    );
  }
}
