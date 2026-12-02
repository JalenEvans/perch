package dev.perch.loader;

import android.content.Context;
import android.content.pm.PackageManager;
import android.os.Bundle;
import io.flutter.embedding.android.FlutterFragmentActivity;

/**
 * The Perch loader's FlutterFragmentActivity: made the superclass of a
 * project's own FlutterFragmentActivity (e.g. for local_auth) in the copy
 * `perch shell build --shell project` builds.
 *
 * <p>Same role as PerchFlutterActivity: adds the asset overlay to this
 * activity's Resources and returns itself as its own package context, so
 * the engine's asset reads see the overlay.
 */
public class PerchFlutterFragmentActivity extends FlutterFragmentActivity {
  @Override
  protected void onCreate(Bundle savedInstanceState) {
    // Before super.onCreate, which creates the FlutterFragment and engine.
    PerchProvider.applyOverlayTo(getResources());
    super.onCreate(savedInstanceState);
  }

  @Override
  public Context createPackageContext(String packageName, int flags)
      throws PackageManager.NameNotFoundException {
    if (getPackageName().equals(packageName)) return this;
    return super.createPackageContext(packageName, flags);
  }
}
