package ai.weloop.weloop_flutter

import android.Manifest
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.MediaStore
import androidx.core.content.FileProvider
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import java.io.File
import java.util.concurrent.TimeUnit

/**
 * The file picker of the widget's page, which Android WebView leaves to the
 * app. It answers with `content://` links: the WebView streams the file from
 * them, so a large video is never copied or held in memory.
 */
class WeloopPlugin :
    FlutterPlugin,
    ActivityAware,
    MethodChannel.MethodCallHandler,
    PluginRegistry.ActivityResultListener,
    PluginRegistry.RequestPermissionsResultListener {
    private class Pick(
        val types: List<String>,
        val isMultiple: Boolean,
        val prefersCamera: Boolean,
        val result: MethodChannel.Result,
    ) {
        /** The files the camera app can write to, with their link. */
        val captures = mutableMapOf<File, Uri>()
    }

    private lateinit var channel: MethodChannel
    private var binding: ActivityPluginBinding? = null
    private var pick: Pick? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel = MethodChannel(binding.binaryMessenger, "ai.weloop.weloop_flutter/files")
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        this.binding = binding
        binding.addActivityResultListener(this)
        binding.addRequestPermissionsResultListener(this)
    }

    override fun onDetachedFromActivity() {
        onDetachedFromActivityForConfigChanges()
        finish(emptyList())
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) =
        onAttachedToActivity(binding)

    override fun onDetachedFromActivityForConfigChanges() {
        binding?.removeActivityResultListener(this)
        binding?.removeRequestPermissionsResultListener(this)
        binding = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "pick") {
            result.notImplemented()
            return
        }
        val activity = binding?.activity
        if (activity == null) {
            result.error("no_activity", "The app is not on screen.", null)
            return
        }
        // A picker that never answered must not block this one.
        finish(emptyList())
        val pick = Pick(
            types = call.argument<List<String>>("types").orEmpty(),
            isMultiple = call.argument<Boolean>("multiple") == true,
            prefersCamera = call.argument<Boolean>("camera") == true,
            result = result,
        )
        this.pick = pick
        // An app that declares the camera permission cannot open the camera
        // app before the user grants it. Other apps need no permission. A user
        // who refused once is not asked on every pick: they get the files.
        if (pick.acceptsCamera &&
            activity.isCameraDeclared() &&
            !activity.isCameraGranted() &&
            !activity.shouldShowRequestPermissionRationale(Manifest.permission.CAMERA)
        ) {
            activity.requestPermissions(arrayOf(Manifest.permission.CAMERA), CAMERA_REQUEST)
        } else {
            show(activity, pick)
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode != CAMERA_REQUEST) {
            return false
        }
        val activity = binding?.activity
        val pick = pick
        if (activity != null && pick != null) {
            show(activity, pick)
        }
        return true
    }

    private fun show(activity: Activity, pick: Pick) {
        try {
            val cameras =
                if (activity.isCameraDeclared() && !activity.isCameraGranted()) {
                    emptyList()
                } else {
                    cameraIntents(activity, pick)
                }
            if (pick.prefersCamera && cameras.isNotEmpty()) {
                try {
                    activity.startActivityForResult(cameras.first(), PICK_REQUEST)
                    return
                } catch (_: ActivityNotFoundException) {
                    // No camera app: the user can still pick a file.
                }
            }
            // Not `ACTION_GET_CONTENT`: Android labels it "Photos & videos" here,
            // which hides that it also opens documents.
            val files = Intent(Intent.ACTION_OPEN_DOCUMENT)
                .addCategory(Intent.CATEGORY_OPENABLE)
                .setType(pick.types.singleOrNull() ?: "*/*")
                .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, pick.isMultiple)
            if (pick.types.size > 1) {
                files.putExtra(Intent.EXTRA_MIME_TYPES, pick.types.toTypedArray())
            }
            val chooser = Intent.createChooser(files, null)
                .putExtra(Intent.EXTRA_INITIAL_INTENTS, cameras.toTypedArray())
            activity.startActivityForResult(chooser, PICK_REQUEST)
        } catch (error: Exception) {
            this.pick = null
            pick.result.error("picker_failed", error.message, null)
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != PICK_REQUEST) {
            return false
        }
        val context = binding?.activity
        val pick = pick
        if (resultCode != Activity.RESULT_OK || context == null || pick == null) {
            finish(emptyList())
            return true
        }
        // The camera app writes to the link it was given and often returns no
        // data, so the file tells whether it was used.
        val captured = pick.captures.filterKeys { it.length() > 0 }.values.toList()
        finish(captured.ifEmpty { data.pickedUris().filter { context.canSend(it) } })
        return true
    }

    private fun finish(uris: List<Uri>) {
        val pick = pick ?: return
        this.pick = null
        pick.result.success(uris.map(Uri::toString))
    }

    private fun cameraIntents(context: Context, pick: Pick): List<Intent> {
        val folder = File(context.cacheDir, "weloop_captures").apply { mkdirs() }
        // An upload can go on after the pick, so only old captures are removed.
        val limit = System.currentTimeMillis() - TimeUnit.DAYS.toMillis(1)
        folder.listFiles()?.filter { it.lastModified() < limit }?.forEach { it.delete() }

        fun intent(action: String, extension: String): Intent {
            val file = File(folder, "${System.currentTimeMillis()}.$extension")
            val uri = FileProvider.getUriForFile(
                context,
                "${context.packageName}.weloop.captures",
                file,
            )
            pick.captures[file] = uri
            return Intent(action)
                .putExtra(MediaStore.EXTRA_OUTPUT, uri)
                .addFlags(
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                        Intent.FLAG_GRANT_READ_URI_PERMISSION,
                )
                .apply { clipData = ClipData.newRawUri(null, uri) }
        }

        return buildList {
            if (pick.accepts("image/jpeg")) {
                add(intent(MediaStore.ACTION_IMAGE_CAPTURE, "jpg"))
            }
            if (pick.accepts("video/mp4")) {
                add(intent(MediaStore.ACTION_VIDEO_CAPTURE, "mp4"))
            }
        }
    }

    private val Pick.acceptsCamera: Boolean
        get() = accepts("image/jpeg") || accepts("video/mp4")

    private fun Pick.accepts(type: String): Boolean =
        types.isEmpty() ||
            types.any { it == type || it == "*/*" || it == "${type.substringBefore('/')}/*" }

    private fun Intent?.pickedUris(): List<Uri> {
        val clip = this?.clipData
        if (clip != null && clip.itemCount > 0) {
            return (0 until clip.itemCount).mapNotNull { clip.getItemAt(it).uri }
        }
        return listOfNotNull(this?.data)
    }

    // The WebView reads whatever the app can read. Another app must not answer
    // with a link to this app's private files and have them uploaded.
    private fun Context.canSend(uri: Uri): Boolean {
        val authority = uri.authority
        if (uri.scheme != "content" || authority == null) {
            return false
        }
        // `user@authority` is a link to another profile, such as work.
        val provider = packageManager.resolveContentProvider(authority.substringAfterLast('@'), 0)
        return provider?.packageName != packageName
    }

    private fun Context.isCameraDeclared(): Boolean =
        packageManager
            .getPackageInfo(packageName, PackageManager.GET_PERMISSIONS)
            .requestedPermissions
            ?.contains(Manifest.permission.CAMERA) == true

    private fun Context.isCameraGranted(): Boolean =
        checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED

    private companion object {
        const val PICK_REQUEST = 0x57E1
        const val CAMERA_REQUEST = 0x57E2
    }
}
