# Project-shell fixtures

Two small apps that CI builds with `perch prepare --shell project`:

| Fixture | What it exercises |
|---|---|
| `kotlin_app` | custom Kotlin `MainActivity` (a `MethodChannel`), `dev`/`prod` flavors with a manifest placeholder, a native plugin (`shared_preferences`), and app resources with the same names as unprefixed Perch dev-menu resources |
| `java_app` | a Java-only app module (`MainActivity.java`; the generator removes the Kotlin the template still applies), which gets the adb-only loader |

Only the files that differ from `flutter create` are committed, because one
Android project can't load on every supported Flutter SDK. Generate an app
(from the repo root) with:

```sh
dart run tool/make_fixture.dart <kotlin_app|java_app> <new-dir> --sdk <flutter-sdk>
```

Nothing here may contain the word "perch" in code or resources: the release
check (`tool/inspect_apk.dart --release`) asserts that a plain release build of
`kotlin_app` carries nothing of it.
