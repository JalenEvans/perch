# perch_loader

The Perch loader: a few Java files (`PerchProvider`, `PerchFlutterActivity`,
`PerchFlutterFragmentActivity`) that perch injects into a copy of your app's
`src/debug` source set to build the project shell. It is not a standalone app
or package.

The provider runs in the app's main process for every start, including
background starts (broadcasts, WorkManager). There it initializes `FlutterLoader`
and may copy the kernel on the main thread, which is fine for a debug tool.
Engine flags from the launch intent aren't applied in the project shell.

It is embedded into the CLI by `packages/perch_cli/tool/embed_loader.dart`.
After editing it, regenerate:

```sh
cd packages/perch_cli && dart run tool/embed_loader.dart
```

`tool/check.dart` fails if the embedded copy is stale.
