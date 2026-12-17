package ai.weloop.weloop_flutter

import android.Manifest
import android.app.Activity
import android.content.ClipData
import android.content.Intent
import android.content.pm.ProviderInfo
import android.net.Uri
import android.provider.MediaStore
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito.mock
import org.mockito.Mockito.`when`
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowActivity.IntentForResult

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class WeloopPluginTest {
    private class Answer : MethodChannel.Result {
        var value: Any? = null

        override fun success(result: Any?) {
            value = result
        }

        override fun error(code: String, message: String?, details: Any?) {
            value = code
        }

        override fun notImplemented() = Unit
    }

    private val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
    private val plugin = WeloopPlugin()

    @Before
    fun attach() {
        val binding = mock(ActivityPluginBinding::class.java)
        `when`(binding.activity).thenReturn(activity)
        plugin.onAttachedToActivity(binding)
        addProvider("app.private.files", activity.packageName)
        addProvider("other.app.files", "other.app")
    }

    private fun addProvider(name: String, owner: String) {
        shadowOf(activity.packageManager).addOrUpdateProvider(
            ProviderInfo().apply {
                authority = name
                packageName = owner
                this.name = "$owner.Provider.$name"
            },
        )
    }

    private fun declareCamera() {
        shadowOf(activity.packageManager)
            .getInternalMutablePackageInfo(activity.packageName)
            .requestedPermissions = arrayOf(Manifest.permission.CAMERA)
    }

    private fun pick(vararg types: String): Answer {
        val answer = Answer()
        plugin.onMethodCall(
            MethodCall("pick", mapOf("types" to types.toList(), "multiple" to true)),
            answer,
        )
        return answer
    }

    private fun shown(): IntentForResult? = shadowOf(activity).nextStartedActivityForResult

    private fun cameras(chooser: IntentForResult?): List<String?> =
        chooser!!
            .intent
            .getParcelableArrayExtra(Intent.EXTRA_INITIAL_INTENTS, Intent::class.java)!!
            .map { it.action }

    private fun answer(data: Intent) =
        plugin.onActivityResult(shown()!!.requestCode, Activity.RESULT_OK, data)

    private fun links(vararg links: String) =
        Intent().apply {
            clipData = ClipData.newRawUri(null, Uri.parse(links.first()))
            links.drop(1).forEach { clipData!!.addItem(ClipData.Item(Uri.parse(it))) }
        }

    @Test
    fun `returns only links to files of other apps`() {
        val answer = pick("application/pdf")
        answer(
            links(
                "content://other.app.files/1",
                "content://app.private.files/secret",
                "content://0@app.private.files/secret",
                "file:///data/data/app/secret",
            ),
        )
        assertEquals(listOf("content://other.app.files/1"), answer.value)
    }

    @Test
    fun `a cancelled pick answers with no file`() {
        val answer = pick("application/pdf")
        plugin.onActivityResult(shown()!!.requestCode, Activity.RESULT_CANCELED, null)
        assertEquals(emptyList<String>(), answer.value)
    }

    @Test
    fun `a new pick ends the one before`() {
        val first = pick("application/pdf")
        val second = pick("application/pdf")
        assertEquals(emptyList<String>(), first.value)
        assertNull(second.value)
    }

    @Test
    fun `offers the camera for the accepted types only`() {
        pick("image/jpeg", "video/mp4")
        assertEquals(
            listOf(MediaStore.ACTION_IMAGE_CAPTURE, MediaStore.ACTION_VIDEO_CAPTURE),
            cameras(shown()),
        )
        pick("application/pdf")
        assertEquals(emptyList<String>(), cameras(shown()))
    }

    @Test
    fun `asks for a declared camera permission, once`() {
        declareCamera()
        pick("image/jpeg")
        assertEquals(
            listOf(Manifest.permission.CAMERA),
            shadowOf(activity).lastRequestedPermission.requestedPermissions.toList(),
        )
        // Android shows the question as an activity of its own: no chooser yet.
        assertEquals("android.content.pm.action.REQUEST_PERMISSIONS", shown()?.intent?.action)
        assertNull(shown())

        shadowOf(activity.packageManager)
            .setShouldShowRequestPermissionRationale(Manifest.permission.CAMERA, true)
        pick("image/jpeg")
        assertEquals(emptyList<String>(), cameras(shown()))
    }
}
