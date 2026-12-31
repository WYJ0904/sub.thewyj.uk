package sub.thewyj.uk.meridian

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.ImageFormat
import android.graphics.SurfaceTexture
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CaptureRequest
import android.media.Image
import android.media.ImageReader
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.util.Size
import android.view.Gravity
import android.view.Surface
import android.view.TextureView
import android.widget.Button
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.MultiFormatReader
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.RGBLuminanceSource
import com.google.zxing.common.HybridBinarizer
import java.util.EnumMap
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Pure Apache-2.0 native Android QR scanner using Camera2 + ZXing core.
 * Zero proprietary Play Services / ML Kit dependencies.
 * Also supports picking a QR image from storage via SAF for devices without
 * a live camera (e.g., emulators or accessibility workflows).
 */
class QrScannerActivity : Activity() {
    companion object {
        const val EXTRA_QR_RESULT = "qr_result"
        private const val REQ_CAMERA_PERM = 9101
        private const val REQ_PICK_IMAGE = 9102
    }

    private lateinit var textureView: TextureView
    private lateinit var statusView: TextView

    private var cameraThread: HandlerThread? = null
    private var cameraHandler: Handler? = null
    private var cameraDevice: CameraDevice? = null
    private var captureSession: CameraCaptureSession? = null
    private var imageReader: ImageReader? = null
    private val finished = AtomicBoolean(false)
    private val decoding = AtomicBoolean(false)

    private val reader: MultiFormatReader by lazy {
        val hints = EnumMap<DecodeHintType, Any>(DecodeHintType::class.java).apply {
            put(DecodeHintType.POSSIBLE_FORMATS, listOf(BarcodeFormat.QR_CODE))
            put(DecodeHintType.TRY_HARDER, true)
        }
        MultiFormatReader().apply { setHints(hints) }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        val root = FrameLayout(this).apply {
            setBackgroundColor(Color.BLACK)
        }
        textureView = TextureView(this)
        root.addView(
            textureView,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT,
            ),
        )

        val overlay = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setBackgroundColor(Color.parseColor("#88000000"))
            setPadding(36, 28, 36, 36)
        }
        statusView = TextView(this).apply {
            text = "将局域网配对二维码置于取景框内"
            setTextColor(Color.WHITE)
            textSize = 15f
            gravity = Gravity.CENTER
        }
        overlay.addView(statusView)

        val btnRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
            setPadding(0, 20, 0, 0)
        }
        val pickBtn = Button(this).apply {
            text = "从相册识别"
            setOnClickListener { openImagePicker() }
        }
        val cancelBtn = Button(this).apply {
            text = "取消"
            setOnClickListener {
                setResult(RESULT_CANCELED)
                finish()
            }
        }
        btnRow.addView(pickBtn)
        btnRow.addView(cancelBtn)
        overlay.addView(btnRow)

        root.addView(
            overlay,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.BOTTOM,
            ),
        )
        setContentView(root)
    }

    override fun onResume() {
        super.onResume()
        startCameraThread()
        if (checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) {
            if (textureView.isAvailable) {
                openCamera()
            } else {
                textureView.surfaceTextureListener = surfaceListener
            }
        } else {
            requestPermissions(arrayOf(Manifest.permission.CAMERA), REQ_CAMERA_PERM)
        }
    }

    override fun onPause() {
        closeCamera()
        stopCameraThread()
        super.onPause()
    }

    private val surfaceListener = object : TextureView.SurfaceTextureListener {
        override fun onSurfaceTextureAvailable(st: SurfaceTexture, w: Int, h: Int) {
            openCamera()
        }

        override fun onSurfaceTextureSizeChanged(st: SurfaceTexture, w: Int, h: Int) {}
        override fun onSurfaceTextureDestroyed(st: SurfaceTexture): Boolean = true
        override fun onSurfaceTextureUpdated(st: SurfaceTexture) {}
    }

    private fun startCameraThread() {
        if (cameraThread != null) return
        cameraThread = HandlerThread("WyjQrCamera").also {
            it.start()
            cameraHandler = Handler(it.looper)
        }
    }

    private fun stopCameraThread() {
        cameraThread?.quitSafely()
        try {
            cameraThread?.join(1000)
        } catch (_: InterruptedException) {}
        cameraThread = null
        cameraHandler = null
    }

    @SuppressLint("MissingPermission")
    private fun openCamera() {
        val manager = getSystemService(Context.CAMERA_SERVICE) as? CameraManager ?: return
        try {
            val camId = manager.cameraIdList.firstOrNull { id ->
                manager.getCameraCharacteristics(id)
                    .get(CameraCharacteristics.LENS_FACING) == CameraCharacteristics.LENS_FACING_BACK
            } ?: manager.cameraIdList.firstOrNull()
            if (camId == null) {
                statusView.text = "未检测到可用摄像头，请使用「从相册识别」"
                return
            }

            val targetSize = choosePreviewSize(manager.getCameraCharacteristics(camId))
            imageReader = ImageReader.newInstance(
                targetSize.width,
                targetSize.height,
                ImageFormat.YUV_420_888,
                2,
            ).apply {
                setOnImageAvailableListener({ ir ->
                    val image = ir.acquireLatestImage() ?: return@setOnImageAvailableListener
                    try {
                        if (!finished.get() && decoding.compareAndSet(false, true)) {
                            val text = decodeYuvImage(image)
                            decoding.set(false)
                            if (!text.isNullOrBlank()) {
                                returnQr(text)
                            }
                        }
                    } finally {
                        image.close()
                    }
                }, cameraHandler)
            }

            manager.openCamera(camId, object : CameraDevice.StateCallback() {
                override fun onOpened(device: CameraDevice) {
                    cameraDevice = device
                    startPreview(device, targetSize)
                }

                override fun onDisconnected(device: CameraDevice) {
                    device.close()
                    cameraDevice = null
                }

                override fun onError(device: CameraDevice, error: Int) {
                    device.close()
                    cameraDevice = null
                    runOnUiThread {
                        statusView.text = "摄像头打开失败（$error），请使用「从相册识别」"
                    }
                }
            }, cameraHandler)
        } catch (t: Throwable) {
            statusView.text = "摄像头不可用，请使用「从相册识别」"
        }
    }

    private fun choosePreviewSize(chars: CameraCharacteristics): Size {
        val map = chars.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
        val choices = map?.getOutputSizes(ImageFormat.YUV_420_888) ?: return Size(640, 480)
        return choices
            .filter { it.width in 480..1280 && it.height in 360..960 }
            .minByOrNull { kotlin.math.abs(it.width * it.height - 640 * 480) }
            ?: choices.minByOrNull { it.width * it.height }
            ?: Size(640, 480)
    }

    private fun startPreview(device: CameraDevice, size: Size) {
        val st = textureView.surfaceTexture ?: return
        st.setDefaultBufferSize(size.width, size.height)
        val previewSurface = Surface(st)
        val readerSurface = imageReader?.surface ?: return
        try {
            val req = device.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW).apply {
                addTarget(previewSurface)
                addTarget(readerSurface)
                set(
                    CaptureRequest.CONTROL_AF_MODE,
                    CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE,
                )
            }
            @Suppress("DEPRECATION")
            device.createCaptureSession(
                listOf(previewSurface, readerSurface),
                object : CameraCaptureSession.StateCallback() {
                    override fun onConfigured(session: CameraCaptureSession) {
                        if (cameraDevice == null) return
                        captureSession = session
                        try {
                            session.setRepeatingRequest(req.build(), null, cameraHandler)
                        } catch (_: Throwable) {}
                    }

                    override fun onConfigureFailed(session: CameraCaptureSession) {
                        runOnUiThread {
                            statusView.text = "预览配置失败，请使用「从相册识别」"
                        }
                    }
                },
                cameraHandler,
            )
        } catch (_: Throwable) {}
    }

    private fun decodeYuvImage(image: Image): String? {
        val yPlane = image.planes.firstOrNull() ?: return null
        val width = image.width
        val height = image.height
        val rowStride = yPlane.rowStride
        val buf = yPlane.buffer
        val data = ByteArray(width * height)
        for (row in 0 until height) {
            buf.position(row * rowStride)
            buf.get(data, row * width, width)
        }
        return try {
            val source = PlanarYUVLuminanceSource(
                data, width, height, 0, 0, width, height, false,
            )
            reader.decodeWithState(BinaryBitmap(HybridBinarizer(source))).text
        } catch (_: Throwable) {
            null
        } finally {
            reader.reset()
        }
    }

    private fun openImagePicker() {
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "image/*"
        }
        @Suppress("DEPRECATION")
        startActivityForResult(intent, REQ_PICK_IMAGE)
    }

    private fun decodeImageUri(uri: Uri) {
        try {
            val stream = contentResolver.openInputStream(uri) ?: return
            val bmp = stream.use { BitmapFactory.decodeStream(it) } ?: run {
                statusView.text = "无法解析所选图片"
                return
            }
            val w = bmp.width
            val h = bmp.height
            if (w <= 0 || h <= 0 || w * h > 16_000_000) {
                bmp.recycle()
                statusView.text = "图片尺寸超出限制"
                return
            }
            val pixels = IntArray(w * h)
            bmp.getPixels(pixels, 0, w, 0, 0, w, h)
            bmp.recycle()
            val source = RGBLuminanceSource(w, h, pixels)
            val text = try {
                reader.decodeWithState(BinaryBitmap(HybridBinarizer(source))).text
            } finally {
                reader.reset()
            }
            if (!text.isNullOrBlank()) {
                returnQr(text)
            } else {
                statusView.text = "图片中未识别到二维码"
            }
        } catch (_: Throwable) {
            statusView.text = "图片中未识别到二维码"
        }
    }

    private fun returnQr(text: String) {
        if (!finished.compareAndSet(false, true)) return
        runOnUiThread {
            setResult(RESULT_OK, Intent().putExtra(EXTRA_QR_RESULT, text))
            finish()
        }
    }

    private fun closeCamera() {
        try {
            captureSession?.close()
        } catch (_: Throwable) {}
        captureSession = null
        try {
            cameraDevice?.close()
        } catch (_: Throwable) {}
        cameraDevice = null
        try {
            imageReader?.close()
        } catch (_: Throwable) {}
        imageReader = null
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_CAMERA_PERM) {
            if (grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
                if (textureView.isAvailable) openCamera() else textureView.surfaceTextureListener = surfaceListener
            } else {
                statusView.text = "未授予相机权限，可使用「从相册识别」"
            }
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQ_PICK_IMAGE && resultCode == RESULT_OK) {
            val uri = data?.data ?: return
            decodeImageUri(uri)
        }
    }
}
