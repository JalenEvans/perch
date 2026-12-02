package dev.perch.loader;

import android.content.Context;
import android.content.pm.PackageManager;
import android.os.Bundle;
import io.flutter.embedding.android.FlutterActivity;

/**
 * The Perch loader's FlutterActivity: `perch shell build --shell project`
 * makes it the superclass of the project's own FlutterActivity (in the copy
 * of the project it builds; the project itself is never changed).
 *
 * <p>Adds PerchProvider's asset overlay to this activity's own Resources, and
 * keeps the engine's asset reads on them: FlutterEngine reads assets through
 * createPackageContext(ownPackage).getAssets(), and the platform builds that
 * context's Resources without our ResourcesLoader.
 */
public class PerchFlutterActivity extends FlutterActivity {
  @Override
  protected void onCreate(Bundle savedInstanceState) {
    // Before super.onCreate, which creates the engine.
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
