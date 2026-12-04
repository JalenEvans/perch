package dev.perch.shell

import android.app.Activity
import android.app.Dialog
import android.content.res.ColorStateList
import android.graphics.Color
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
 * The shake dev menu: a branded, native bottom sheet over the running project
 * (a [Dialog] with a custom layout, no Material Components, no AppCompat).
 *
 * Presentation only: what each row does is decided by the caller through
 * [Actions]. Back, a tap on the scrim and the system back gesture close it.
 */
class DevMenuSheet(
    private val activity: Activity,
    private val model: Model,
    private val actions: Actions,
) {
    /** What the header and the footer show. */
    data class Model(
        val projectName: String,
        /** `name · host:port` of the paired laptop, or empty. */
        val serverLine: String,
        val shellVersion: String,
    )

    class Actions(
        val restartProject: () -> Unit,
        val backToPerch: () -> Unit,
        val disconnect: () -> Unit,
    )

    private var dialog: Dialog? = null
    private var closing = false

    /** Shows the sheet; [onDismissed] runs once, however it goes away. */
    fun show(onDismissed: () -> Unit) {
        val dialog = Dialog(activity, R.style.PerchSheetDialog)
        this.dialog = dialog
        dialog.setContentView(R.layout.perch_dev_menu)
        dialog.setOnDismissListener { onDismissed() }
        dialog.setOnKeyListener { _, keyCode, event ->
            if (keyCode == KeyEvent.KEYCODE_BACK && event.action == KeyEvent.ACTION_UP) {
                close()
                true
            } else {
                false
            }
        }
        val root = dialog.findViewById<View>(R.id.perch_menu_root)
        val sheet = dialog.findViewById<ViewGroup>(R.id.perch_menu_sheet)

        configureWindow(dialog, root, sheet)
        bindHeader(sheet)
        bindRows(dialog, sheet)
        bindFooter(sheet)

        root.setOnClickListener { close() }
        sheet.setOnClickListener { }
        dialog.show()
        root.startAnimation(AnimationUtils.loadAnimation(activity, R.anim.perch_scrim_in))
        sheet.startAnimation(AnimationUtils.loadAnimation(activity, R.anim.perch_sheet_in))
    }

    // -- the window ------------------------------------------------------------

    private fun configureWindow(dialog: Dialog, root: View, sheet: ViewGroup) {
        val density = activity.resources.displayMetrics.density
        val widthDp = activity.resources.configuration.screenWidthDp
        if (widthDp > MAX_WIDTH_DP) {
            sheet.layoutParams = sheet.layoutParams.also { it.width = (MAX_WIDTH_DP * density).toInt() }
        }
        val window = dialog.window ?: return
        window.setLayout(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
        // Edge to edge: the sheet reaches under the gesture bar and pads itself.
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
            val bars = insets.getInsets(WindowInsets.Type.systemBars())
            sheet.setPadding(sheet.paddingLeft, sheet.paddingTop, sheet.paddingRight, basePadding + bars.bottom)
            insets
        }
    }

    // -- the content -----------------------------------------------------------

    private fun bindHeader(sheet: ViewGroup) {
        val project = sheet.findViewById<TextView>(R.id.perch_menu_project)
        val server = sheet.findViewById<TextView>(R.id.perch_menu_server)
        project.text = model.projectName
        server.text = model.serverLine
        server.visibility = if (model.serverLine.isEmpty()) View.GONE else View.VISIBLE
        // One stop for the screen reader: "Perch, <project>, <server>".
        val header = sheet.findViewById<View>(R.id.perch_menu_header)
        header.contentDescription = listOf(
            activity.getString(R.string.perch_menu_title),
            model.projectName,
            model.serverLine,
        ).filter { it.isNotEmpty() }.joinToString(", ")
        project.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        server.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
    }

    private fun bindRows(dialog: Dialog, sheet: ViewGroup) {
        bindRow(
            sheet.findViewById(R.id.perch_menu_restart),
            R.drawable.ic_perch_restart,
            R.string.perch_menu_restart,
            R.string.perch_menu_restart_hint,
            destructive = false,
        ) { dialog.dismiss(); actions.restartProject() }
        bindRow(
            sheet.findViewById(R.id.perch_menu_back),
            R.drawable.ic_perch_back,
            R.string.perch_menu_back,
            R.string.perch_menu_back_hint,
            destructive = false,
        ) { dialog.dismiss(); actions.backToPerch() }
        bindRow(
            sheet.findViewById(R.id.perch_menu_disconnect),
            R.drawable.ic_perch_disconnect,
            R.string.perch_menu_disconnect,
            R.string.perch_menu_disconnect_hint,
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
        val titleText = activity.getString(title)
        val subtitleText = activity.getString(subtitle)
        row.findViewById<ImageView>(R.id.perch_row_icon).setImageResource(icon)
        row.findViewById<TextView>(R.id.perch_row_title).text = titleText
        row.findViewById<TextView>(R.id.perch_row_subtitle).text = subtitleText
        if (destructive) {
            val danger = activity.getColor(R.color.perch_danger)
            row.findViewById<TextView>(R.id.perch_row_title).setTextColor(danger)
            row.findViewById<ImageView>(R.id.perch_row_icon).imageTintList = ColorStateList.valueOf(danger)
            row.findViewById<View>(R.id.perch_row_icon_bg).setBackgroundResource(R.drawable.perch_icon_bg_danger)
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

    private fun bindFooter(sheet: ViewGroup) {
        sheet.findViewById<TextView>(R.id.perch_menu_version).text = versionLine(activity, model.shellVersion)
    }

    // -- closing ---------------------------------------------------------------

    /** Slides the sheet down, fades the scrim, then dismisses. */
    private fun close() {
        val dialog = dialog ?: return
        if (closing) return
        closing = true
        val root = dialog.findViewById<View>(R.id.perch_menu_root)
        val sheet = dialog.findViewById<View>(R.id.perch_menu_sheet)
        val out = AnimationUtils.loadAnimation(activity, R.anim.perch_sheet_out)
        out.setAnimationListener(object : Animation.AnimationListener {
            override fun onAnimationStart(animation: Animation) {}
            override fun onAnimationRepeat(animation: Animation) {}
            override fun onAnimationEnd(animation: Animation) {
                if (dialog.isShowing) dialog.dismiss()
            }
        })
        root.startAnimation(AnimationUtils.loadAnimation(activity, R.anim.perch_scrim_out))
        sheet.startAnimation(out)
    }

    companion object {
        private const val MAX_WIDTH_DP = 520

        /** `Perch shell 3.50.0 · engine 371f772` (the version name when it is not a Perch one). */
        fun versionLine(activity: Activity, shellVersion: String): String {
            val engine = engineRevOf(shellVersion)
            if (engine == null) return activity.getString(R.string.perch_menu_version_plain, shellVersion)
            return activity.getString(
                R.string.perch_menu_version,
                shellVersion.substringBefore("-perch-"),
                engine.take(7),
            )
        }
    }
}
