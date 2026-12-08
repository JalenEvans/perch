package dev.perch.shell.wifi

import java.io.File

/** Where a project shell's Dart code comes from at start. */
sealed class BootSource {
    /** The kernel pushed over adb (`<root>/kernel_blob.bin`). */
    object Adb : BootSource() {
        override fun toString(): String = "Adb"
    }

    /** The project synced over Wi-Fi. */
    data class Wifi(val projectId: String) : BootSource()

    /** The app's own build (the kernel inside the APK). */
    object OwnBuild : BootSource() {
        override fun toString(): String = "OwnBuild"
    }
}

/**
 * What a project shell boots: the [source], its [kernel] (null for the own
 * build), the [overlayRoot] of its assets (a `res` dir holding
 * `assets/flutter_assets`, else null), and [kernelId], an opaque one-line
 * token naming exactly that kernel (null for the own build).
 */
data class BootPlan(
    val source: BootSource,
    val kernel: File?,
    val overlayRoot: File?,
    val kernelId: String?,
)

/**
 * The [BootPlan] of a project shell named [shellVersionName], from the files
 * under [root] (`filesDir/perch`). Read-only; the rules of [ModeResolver]
 * (the newest valid source wins, a tie goes to Wi-Fi), unless the app's own
 * build was requested ([ownBuildRequested]). [installedAt] (the app's
 * `lastUpdateTime`) is part of the kernel id: an install re-extracts the
 * APK's kernel, so a kernel swapped in before it must be copied again.
 */
fun resolveBootPlan(
    root: File,
    shellVersionName: String,
    ownBuildRequested: Boolean = false,
    installedAt: Long = 0L,
): BootPlan {
    val ownBuild = BootPlan(BootSource.OwnBuild, null, null, null)
    if (ownBuildRequested || !root.isDirectory) return ownBuild
    return when (val mode = ModeResolver(root, shellVersionName).resolve()) {
        Mode.Adb -> {
            val kernel = File(root, KERNEL)
            BootPlan(
                BootSource.Adb,
                kernel,
                overlayOf(File(root, "res")),
                "adb:${kernel.lastModified()}:$installedAt",
            )
        }
        is Mode.Wifi -> {
            val store = ProjectStore(root)
            val manifest = store.manifest(mode.projectId) ?: return ownBuild
            BootPlan(
                BootSource.Wifi(mode.projectId),
                store.kernelFile(mode.projectId),
                overlayOf(store.assetsRoot(mode.projectId)),
                "wifi:${mode.projectId}:${manifest.rev}:${manifest.kernel.sha256}:$installedAt",
            )
        }
        Mode.Launcher -> ownBuild
    }
}

/** [res] when it holds `assets/flutter_assets`, else null. */
private fun overlayOf(res: File): File? =
    if (File(res, "assets/flutter_assets").isDirectory) res else null

private const val KERNEL = "kernel_blob.bin"

/** What to do with the extracted kernel before the engine starts. */
enum class SwapAction {
    /** Replace it with the plan's kernel. */
    COPY,

    /** It already is the plan's kernel. */
    KEEP,

    /** Put the APK's own kernel back (a kernel was swapped in before). */
    RESTORE,

    /** It is the APK's own, and stays so. */
    NONE,
}

/**
 * The [SwapAction] for [plan], given the [marker] written when the extracted
 * kernel was last replaced (its kernel id; null when it is the APK's own).
 */
fun swapAction(plan: BootPlan, marker: String?): SwapAction = when {
    plan.kernel == null -> if (marker != null) SwapAction.RESTORE else SwapAction.NONE
    marker == plan.kernelId -> SwapAction.KEEP
    else -> SwapAction.COPY
}

/**
 * The marker while the extracted kernel is being replaced or restored: it
 * never names a kernel, so a start after an interrupted swap redoes it
 * ([swapAction] copies or restores again) instead of keeping a half-done one.
 */
const val SWAP_PENDING = "pending"

/** Where the id of the kernel swapped into the extracted file is kept. */
interface SwapMarker {
    /** The marker's value, or null when there is none (the APK's own kernel). */
    fun read(): String?

    fun write(value: String)

    fun delete()
}

/** A [SwapMarker] in [file] (its text, trimmed). */
class FileSwapMarker(private val file: File) : SwapMarker {
    override fun read(): String? = if (file.isFile) file.readText().trim() else null

    override fun write(value: String) = file.writeText(value)

    override fun delete() {
        file.delete()
    }
}

/**
 * Replaces the extracted kernel as [swapAction] says for [plan] and [marker]:
 * COPY marks [SWAP_PENDING], runs [copy], then writes the kernel id; RESTORE
 * marks [SWAP_PENDING], runs [restore], then deletes the marker; KEEP and NONE
 * touch nothing. The marker never vouches for a kernel that is not in place.
 *
 * Never throws an Exception. Returns the plan that really boots: [plan] when
 * it worked, else the own-build plan (the marker stays pending, or untouched
 * when it could not be written, in which case nothing was copied).
 */
fun performSwap(
    plan: BootPlan,
    marker: SwapMarker,
    copy: () -> Unit,
    restore: () -> Unit,
): BootPlan {
    val ownBuild = BootPlan(BootSource.OwnBuild, null, null, null)
    return try {
        when (swapAction(plan, marker.read())) {
            SwapAction.KEEP, SwapAction.NONE -> plan
            SwapAction.COPY -> {
                marker.write(SWAP_PENDING)
                copy()
                marker.write(plan.kernelId ?: SWAP_PENDING)
                if (plan.kernelId == null) ownBuild else plan
            }
            SwapAction.RESTORE -> {
                marker.write(SWAP_PENDING)
                restore()
                marker.delete()
                ownBuild
            }
        }
    } catch (e: Exception) {
        ownBuild
    }
}

/**
 * The engine arguments for [plan]: the VM service bound to the Wi-Fi address
 * ([vmServiceEngineArgs]) for a Wi-Fi project, none otherwise (adb keeps the
 * loopback VM service it is forwarded to).
 */
fun engineArgsFor(plan: BootPlan, interfaces: Map<String, List<String>>): List<String> =
    if (plan.source is BootSource.Wifi) vmServiceEngineArgs(interfaces) else emptyList()
