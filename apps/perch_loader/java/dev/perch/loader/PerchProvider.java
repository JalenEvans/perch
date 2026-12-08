package dev.perch.loader;

import android.app.Application;
import android.content.ContentProvider;
import android.content.ContentValues;
import android.content.Context;
import android.content.pm.PackageManager;
import android.content.res.Resources;
import android.content.res.loader.ResourcesLoader;
import android.content.res.loader.ResourcesProvider;
import android.database.Cursor;
import android.net.Uri;
import android.os.Build;
import android.os.Process;
import android.util.Log;
import io.flutter.FlutterInjector;
import io.flutter.embedding.engine.loader.FlutterLoader;
import io.flutter.util.PathUtils;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.lang.reflect.Method;

/**
 * The Perch loader, injected (debug source set only) into the copy of a
 * project that `perch shell build --shell project` builds, so the project's
 * own debug APK can boot kernels and assets pushed by perch.
 *
 * <p>Content providers are created before Application.onCreate and before any
 * activity, so onCreate is early enough to swap the extracted Flutter kernel
 * for one pushed by perch (the same rules as the generic shell's
 * KernelSwap.kt: the pushed kernel must be stamped with this APK's
 * versionName), and to prepare an asset overlay for the pushed assets.
 *
 * <p>The overlay is added to the application's Resources here, and the
 * Perch activities also add the same loader to their own Resources (an
 * activity gets a Resources object of its own).
 */
public final class PerchProvider extends ContentProvider {
  private static final String TAG = "Perch";
  private static final String KERNEL = "kernel_blob.bin";
  // Written by the CLI next to the pushed kernel: the versionName it was
  // pushed for.
  private static final String KERNEL_STAMP = "kernel.shell";
  // Marks the extracted kernel as replaced, so a later launch without a
  // usable pushed kernel restores the APK's own.
  private static final String SWAPPED_MARKER = ".perch_kernel_swapped";

  /** The overlay loader (a ResourcesLoader on API 30+), or null if none. */
  private static Object overlayLoader;

  @Override
  public boolean onCreate() {
    Context context = getContext();
    if (context == null) return true;
    Log.i(TAG, "PerchProvider.onCreate pid=" + Process.myPid() + " process=" + processName());

    // An app that compiles Kotlin also has the Wi-Fi loader
    // (PerchProjectWifi): it decides between the adb kernel, the Wi-Fi project
    // and the app's own build. Found by reflection, so a Java-only app (which
    // has no such class) builds and keeps the adb path below.
    Method wifiBoot = wifiBoot();
    if (wifiBoot != null) {
      try {
        String overlay = (String) wifiBoot.invoke(null, context);
        if (overlay != null) {
          prepareOverlay(new File(overlay));
          applyOverlayTo(context.getResources());
        } else {
          Log.i(TAG, "No asset overlay");
        }
        return true;
      } catch (Exception e) {
        Log.e(TAG, "The Wi-Fi loader failed; using the adb loader", e);
      }
    }

    boolean kernelInUse = swapKernel(context);
    if (kernelInUse) {
      Context app = context.getApplicationContext() != null ? context.getApplicationContext() : context;
      prepareOverlay(new File(app.getFilesDir(), "perch/res"));
      applyOverlayTo(context.getResources());
    } else {
      Log.i(TAG, "No asset overlay (pushed kernel not in use)");
    }
    return true;
  }

  /** PerchProjectWifi.boot(Context), or null when this app has no Wi-Fi loader. */
  private static Method wifiBoot() {
    // The Wi-Fi client needs API 29 (the network's blocked status).
    if (Build.VERSION.SDK_INT < 29) return null;
    try {
      return Class.forName("dev.perch.loader.PerchProjectWifi").getMethod("boot", Context.class);
    } catch (ClassNotFoundException | NoSuchMethodException e) {
      return null;
    }
  }

  private static String processName() {
    return Build.VERSION.SDK_INT >= 28 ? Application.getProcessName() : "?";
  }

  // ---------------------------------------------------------------- kernel

  /**
   * Swaps the extracted kernel for the pushed one when its stamp matches this
   * APK's versionName. Returns true when the engine will boot the pushed
   * kernel (swapped or unchanged), false otherwise.
   */
  private static boolean swapKernel(Context context) {
    Context appContext = context.getApplicationContext() != null
        ? context.getApplicationContext()
        : context;
    FlutterLoader loader = FlutterInjector.instance().flutterLoader();
    // Run the loader now (later calls are no-ops) so extraction is finished
    // before we touch the file. Null args: launch-intent engine flags aren't
    // available in a provider.
    loader.startInitialization(appContext);
    loader.ensureInitializationComplete(appContext, null);

    String assetsDirName = loader.findAppBundlePath();
    File assetsDir = new File(PathUtils.getDataDirectory(appContext), assetsDirName);
    File target = new File(assetsDir, KERNEL);
    File marker = new File(assetsDir, SWAPPED_MARKER);

    if (!target.exists()) {
      Log.i(TAG, "No extracted kernel at " + target.getPath() + "; not swapping");
      return false;
    }

    File pushed = new File(appContext.getFilesDir(), "perch/" + KERNEL);
    try {
      boolean usePushed = pushed.isFile();
      if (usePushed) {
        File stampFile = new File(appContext.getFilesDir(), "perch/" + KERNEL_STAMP);
        String stamp = stampFile.isFile() ? readText(stampFile).trim() : null;
        String shellVersion = versionName(appContext);
        if (stamp == null || !stamp.equals(shellVersion)) {
          Log.i(TAG, "Ignoring pushed kernel stamped for "
              + (stamp == null ? "missing" : stamp) + " (shell is " + shellVersion + ")");
          usePushed = false;
        }
      }

      if (usePushed
          && marker.exists()
          && target.length() == pushed.length()
          && target.lastModified() >= pushed.lastModified()) {
        Log.i(TAG, "Kernel unchanged; skipping copy: " + target.getPath());
        return true;
      } else if (usePushed) {
        // Marker first: dying between the two only causes a harmless restore.
        marker.createNewFile();
        replaceAtomically(target, new FileInputStream(pushed));
        Log.i(TAG, "Swapped kernel: " + pushed.getPath() + " -> " + target.getPath());
        return true;
      } else if (marker.exists()) {
        replaceAtomically(target, appContext.getAssets().open(assetsDirName + "/" + KERNEL));
        marker.delete();
        Log.i(TAG, "No pushed kernel at " + pushed.getPath()
            + "; restored APK kernel at " + target.getPath());
        return false;
      } else {
        Log.i(TAG, "No pushed kernel at " + pushed.getPath()
            + "; booting APK kernel at " + target.getPath());
        return false;
      }
    } catch (Exception e) {
      Log.e(TAG, "Kernel swap failed; booting " + target.getPath() + " as is", e);
      return false;
    }
  }

  @SuppressWarnings("deprecation")
  private static String versionName(Context context) throws PackageManager.NameNotFoundException {
    return context.getPackageManager().getPackageInfo(context.getPackageName(), 0).versionName;
  }

  /** Copies [source] (closed afterwards) to a temp file, then renames it. */
  private static void replaceAtomically(File target, InputStream source) throws IOException {
    File tmp = new File(target.getParentFile(), KERNEL + ".perch-tmp");
    try {
      try (InputStream in = source; OutputStream out = new FileOutputStream(tmp)) {
        byte[] buffer = new byte[64 * 1024];
        int n;
        while ((n = in.read(buffer)) != -1) out.write(buffer, 0, n);
      }
      // rename(2): atomic within a directory, replacing the target.
      if (!tmp.renameTo(target)) throw new IOException("rename to " + target + " failed");
    } finally {
      tmp.delete();
    }
  }

  private static String readText(File file) throws IOException {
    try (InputStream in = new FileInputStream(file)) {
      StringBuilder text = new StringBuilder();
      byte[] buffer = new byte[256];
      int n;
      while ((n = in.read(buffer)) != -1) text.append(new String(buffer, 0, n, "UTF-8"));
      return text.toString();
    }
  }

  // --------------------------------------------------------------- overlay

  private static void prepareOverlay(File root) {
    File flutterAssets = new File(root, "assets/flutter_assets");
    if (!flutterAssets.isDirectory()) {
      Log.i(TAG, "No asset overlay");
      return;
    }
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
      Log.i(TAG, "No asset overlay (needs API 30, device is " + Build.VERSION.SDK_INT + ")");
      return;
    }
    try {
      ResourcesLoader loader = new ResourcesLoader();
      // A directory provider serves <root>/assets/... like an APK's assets.
      loader.addProvider(ResourcesProvider.loadFromDirectory(root.getPath(), null));
      overlayLoader = loader;
      Log.i(TAG, "Asset overlay: " + root.getPath());
    } catch (Exception e) {
      Log.e(TAG, "Asset overlay failed; using the APK's assets", e);
    }
  }

  /**
   * Adds the prepared overlay (if any) to [resources]. Called for the
   * application's Resources and by the Perch activities for their own.
   */
  static void applyOverlayTo(Resources resources) {
    if (overlayLoader == null || Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return;
    try {
      // addLoaders leaves the list unchanged if the loader is already there.
      resources.addLoaders((ResourcesLoader) overlayLoader);
    } catch (Exception e) {
      Log.e(TAG, "Adding the asset overlay failed", e);
    }
  }

  // ------------------------------------------------- unused provider API

  @Override
  public Cursor query(Uri uri, String[] projection, String selection, String[] selectionArgs,
      String sortOrder) {
    return null;
  }

  @Override
  public String getType(Uri uri) {
    return null;
  }

  @Override
  public Uri insert(Uri uri, ContentValues values) {
    return null;
  }

  @Override
  public int delete(Uri uri, String selection, String[] selectionArgs) {
    return 0;
  }

  @Override
  public int update(Uri uri, ContentValues values, String selection, String[] selectionArgs) {
    return 0;
  }
}
