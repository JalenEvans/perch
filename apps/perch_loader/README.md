# perch_loader

The Perch loader: a few Java files (`PerchProvider`, `PerchFlutterActivity`,
`PerchFlutterFragmentActivity`) that perch injects into a copy of your app's
`src/debug` source set to build the project shell. It is not a standalone app
or package.

It is embedded into the CLI by `packages/perch_cli/tool/embed_loader.dart`.
After editing it, regenerate:

```sh
cd packages/perch_cli && dart run tool/embed_loader.dart
```

`tool/check.sh` fails if the embedded copy is stale.
