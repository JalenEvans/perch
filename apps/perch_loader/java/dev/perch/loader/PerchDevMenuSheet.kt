package dev.perch.loader

import android.app.Activity
import android.app.Dialog
import android.content.res.ColorStateList
import android.graphics.Color
import android.os.Build
import android.util.Log
import android.view.KeyEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.accessibility.AccessibilityNodeInfo
import android.view.animation.Animation
import android.view.animation.AnimationUtils
import android.widget.ImageView
import android.widget.TextView
import dev.perch.shell.wifi.engineRevOf

/**
 * The shake dev menu of a project shell: the generic shell's branded bottom
 * sheet (a [Dialog] with a custom layout) over the user's own app.
 *
 * The app's resource class lives in a package that differs per app, so every
 * resource is looked up by name; all names are `perch_` prefixed. The app may
 * run below Android 11, where the sheet simply stops above the system bar.
 *
 * Presentation only: what each row does is decided by the caller through
 * [Actions]. Back, a tap on the scrim and the system back gesture close it.
 */
internal class PerchDevMenuSheet(
    private val activity: Activity,
    private val model: Model,
    private val actions: Actions,
) {
    /** What the header and the footer show. */
    class Model(
        /** The Wi-Fi project's name, else the app's own label, or null. */
        val projectName: String?,
        /** The paired laptop's name, or null when there is no pairing. */
        val serverName: String?,
        /** The paired laptop's `host:port`, or null. */
        val serverAddress: String?,
        val shellVersion: String,
    )

    class Actions(
        val restartProject: () -> Unit,
        val runOwnBuild: () -> Unit,
        val disconnect: () -> Unit,
    )

    private var dialog: Dialog? = null
    private var closing = false

    /** Shows the sheet; [onDismissed] runs once, however it goes away. */
    fun show(onDismissed: () -> Unit) {
        val dialog = Dialog(activity, id("perch_sheet_dialog", "style"))
        this.dialog = dialog
        dialog.setContentView(id("perch_dev_menu", "layout"))
        dialog.setOnDismissListener { onDismissed() }
        dialog.setOnKeyListener { _, keyCode, event ->
            if (keyCode == KeyEvent.KEYCODE_BACK && event.action == KeyEvent.ACTION_UP) {
                close()
                true
            } else {
                false
            }
        }
        val root = dialog.findViewById<View>(id("perch_menu_root", "id"))
        val sheet = dialog.findViewById<ViewGroup>(id("perch_menu_sheet", "id"))

        configureWindow(dialog, root, sheet)
        bindHeader(sheet)
        sheet.findViewById<View>(id("perch_menu_close", "id")).setOnClickListener { close() }
        bindRows(dialog, sheet)
        sheet.findViewById<TextView>(id("perch_menu_version", "id")).text = versionLine()

        root.setOnClickListener { close() }
        sheet.setOnClickListener { }
        dialog.show()
        root.startAnimation(animation(id("perch_scrim_in", "anim")))
        sheet.startAnimation(animation(id("perch_sheet_in", "anim")))
    }

    // -- resources -------------------------------------------------------------

    private fun id(name: String, type: String): Int {
        val found = activity.resources.getIdentifier(name, type, activity.packageName)
        check(found != 0) { "Missing Perch resource $type/$name" }
        return found
    }

    private fun text(resource: Int, vararg args: Any): String =
        if (args.isEmpty()) activity.getString(resource) else activity.getString(resource, *args)

    private fun animation(resource: Int): Animation = AnimationUtils.loadAnimation(activity, resource)

    @Suppress("DEPRECATION")
    private fun color(resource: Int): Int =
        if (Build.VERSION.SDK_INT >= 23) activity.getColor(resource) else activity.resources.getColor(resource)

    // -- the window ------------------------------------------------------------

    private fun configureWindow(dialog: Dialog, root: View, sheet: ViewGroup) {
        val density = activity.resources.displayMetrics.density
        val widthDp = activity.resources.configuration.screenWidthDp
        if (widthDp > MAX_WIDTH_DP) {
            sheet.layoutParams = sheet.layoutParams.also { it.width = (MAX_WIDTH_DP * density).toInt() }
        }
        val window = dialog.window ?: return
        window.setLayout(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
        if (Build.VERSION.SDK_INT >= 30) {
            edgeToEdge(dialog, root, sheet)
        } else {
            // The window ends above the navigation bar: give the bar the
            // sheet's colour so the two read as one surface.
            @Suppress("DEPRECATION")
            window.navigationBarColor = color(id("perch_sheet_surface", "color"))
        }
    }

    /** Android 11+: the sheet reaches under the gesture bar and pads itself. */
    @Suppress("DEPRECATION")
    private fun edgeToEdge(dialog: Dialog, root: View, sheet: ViewGroup) {
        if (Build.VERSION.SDK_INT < 30) return
        val window = dialog.window ?: return
        window.setDecorFitsSystemWindows(false)
        window.statusBarColor = Color.TRANSPARENT
        window.navigationBarColor = Color.TRANSPARENT
        window.isNavigationBarContrastEnforced = false
        // The sheet is dark: light system bar icons.
        window.insetsController?.setSystemBarsAppearance(
            0,
            WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS or
                WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS,
        )
        val basePadding = sheet.paddingBottom
        root.setOnApplyWindowInsetsListener { _, insets ->
            if (Build.VERSION.SDK_INT >= 30) {
                val bars = insets.getInsets(WindowInsets.Type.systemBars())
                sheet.setPadding(sheet.paddingLeft, sheet.paddingTop, sheet.paddingRight, basePadding + bars.bottom)
            }
            insets
        }
    }

    // -- the content -----------------------------------------------------------

    private fun bindHeader(sheet: ViewGroup) {
        val name = model.projectName ?: text(id("perch_menu_unknown_project", "string"))
        val project = sheet.findViewById<TextView>(id("perch_menu_project", "id"))
        project.text = name
        // The pill says where the project comes from: "Connected · 192.168.1.86".
        val address = model.serverAddress
        val host = address?.substringBeforeLast(':')
        if (address == null || host.isNullOrEmpty()) {
            sheet.findViewById<View>(id("perch_menu_pill", "id")).visibility = View.GONE
        } else {
            sheet.findViewById<TextView>(id("perch_menu_pill_text", "id")).text =
                text(id("perch_menu_connected", "string"), host)
        }
        // One stop for the screen reader: "Perch, <project>, connected to <server> at <address>".
        val connection = if (address == null) {
            null
        } else {
            text(id("perch_menu_connected_description", "string"), model.serverName ?: address, address)
        }
        sheet.findViewById<View>(id("perch_menu_header", "id")).contentDescription = listOfNotNull(
            text(id("perch_menu_title", "string")),
            name,
            connection,
        ).joinToString(", ")
        project.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
    }

    private fun bindRows(dialog: Dialog, sheet: ViewGroup) {
        bindRow(
            sheet.findViewById(id("perch_menu_restart", "id")),
            id("perch_ic_lucide_rotate_cw", "drawable"),
            id("perch_menu_restart", "string"),
            id("perch_menu_restart_hint", "string"),
            destructive = false,
        ) { dialog.dismiss(); actions.restartProject() }
        bindRow(
            sheet.findViewById(id("perch_menu_own_build", "id")),
            id("perch_ic_lucide_house", "drawable"),
            id("perch_menu_own_build", "string"),
            id("perch_menu_own_build_hint", "string"),
            destructive = false,
        ) { dialog.dismiss(); actions.runOwnBuild() }
        bindRow(
            sheet.findViewById(id("perch_menu_disconnect", "id")),
            id("perch_ic_lucide_unplug", "drawable"),
            id("perch_menu_disconnect", "string"),
            id("perch_menu_disconnect_hint", "string"),
            destructive = true,
        ) { dialog.dismiss(); actions.disconnect() }
    }

    private fun bindRow(
        row: View,
        icon: Int,
        title: Int,
        subtitle: Int,
        destructive: Boolean,
        onClick: () -> Unit,
    ) {
        val titleText = text(title)
        val subtitleText = text(subtitle)
        val image = row.findViewById<ImageView>(id("perch_row_icon", "id"))
        val titleView = row.findViewById<TextView>(id("perch_row_title", "id"))
        image.setImageResource(icon)
        titleView.text = titleText
        row.findViewById<TextView>(id("perch_row_subtitle", "id")).text = subtitleText
        if (destructive) {
            val danger = color(id("perch_danger", "color"))
            titleView.setTextColor(danger)
            image.imageTintList = ColorStateList.valueOf(danger)
            row.findViewById<View>(id("perch_row_icon_bg", "id"))
                .setBackgroundResource(id("perch_icon_bg_danger", "drawable"))
            // Not a place to go to: no chevron.
            row.findViewById<View>(id("perch_row_chevron", "id")).visibility = View.GONE
        }
        // The title and the subtitle are read together, as a button.
        row.contentDescription = "$titleText. $subtitleText"
        row.accessibilityDelegate = object : View.AccessibilityDelegate() {
            override fun onInitializeAccessibilityNodeInfo(host: View, info: AccessibilityNodeInfo) {
                super.onInitializeAccessibilityNodeInfo(host, info)
                info.className = "android.widget.Button"
            }
        }
        row.setOnClickListener { onClick() }
    }

    /** `Perch shell 3.50.0 · engine 371f772` (the version name when it is not a Perch one). */
    private fun versionLine(): String {
        val version = model.shellVersion
        val engine = engineRevOf(version) ?: return text(id("perch_menu_version_plain", "string"), version)
        return text(id("perch_menu_version", "string"), version.substringBefore("-perch-"), engine.take(7))
    }

    // -- closing ---------------------------------------------------------------

    /** Slides the sheet down, fades the scrim, then dismisses. */
    private fun close() {
        val dialog = dialog ?: return
        if (closing) return
        closing = true
        try {
            val root = dialog.findViewById<View>(id("perch_menu_root", "id"))
            val sheet = dialog.findViewById<View>(id("perch_menu_sheet", "id"))
            val out = animation(id("perch_sheet_out", "anim"))
            out.setAnimationListener(object : Animation.AnimationListener {
                override fun onAnimationStart(animation: Animation) {}
                override fun onAnimationRepeat(animation: Animation) {}
                override fun onAnimationEnd(animation: Animation) {
                    if (dialog.isShowing) dialog.dismiss()
                }
            })
            root.startAnimation(animation(id("perch_scrim_out", "anim")))
            sheet.startAnimation(out)
        } catch (e: RuntimeException) {
            Log.w("Perch", "Could not animate the menu away", e)
            dialog.dismiss()
        }
    }

    private companion object {
        const val MAX_WIDTH_DP = 520
    }
}
