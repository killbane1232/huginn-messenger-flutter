package com.huginn.rustclient;

import android.Manifest;
import android.app.Activity;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.graphics.ImageFormat;
import android.hardware.camera2.*;
import android.hardware.camera2.params.StreamConfigurationMap;
import android.media.Image;
import android.media.ImageReader;
import android.os.*;
import android.util.Size;
import android.view.*;
import android.widget.*;
import java.nio.ByteBuffer;
import java.util.Arrays;

/** Private camera preview. Only decoded text crosses the activity boundary. */
public final class QrActivity extends Activity implements SurfaceHolder.Callback {
    static { System.loadLibrary("huginn_mobile"); }
    private static native String decode(byte[] luma, int width, int height);

    private SurfaceView preview;
    private FrameLayout stage;
    private String cameraId;
    private Size size;
    private boolean rotated, resumed;
    private Session active;

    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        LinearLayout layout = new LinearLayout(this);
        layout.setOrientation(LinearLayout.VERTICAL);
        layout.setBackgroundColor(Color.BLACK);
        layout.setFitsSystemWindows(true);
        TextView hint = new TextView(this);
        hint.setText("Наведите камеру на QR-код");
        hint.setTextColor(Color.WHITE);
        hint.setTextSize(18);
        hint.setGravity(Gravity.CENTER);
        int margin = Math.round(16 * getResources().getDisplayMetrics().density);
        hint.setPadding(margin, margin, margin, margin);
        layout.addView(hint);
        stage = new FrameLayout(this);
        layout.addView(stage, new LinearLayout.LayoutParams(-1, 0, 1));
        preview = new SurfaceView(this);
        preview.setSecure(true);
        preview.getHolder().addCallback(this);
        stage.addView(preview);
        stage.addOnLayoutChangeListener((v,l,t,r,b,ol,ot,or,ob) -> fitPreview());
        Button cancel = new Button(this);
        cancel.setText("Отмена");
        cancel.setAllCaps(false);
        cancel.setOnClickListener(v -> finish());
        LinearLayout.LayoutParams button = new LinearLayout.LayoutParams(-1, -2);
        button.setMargins(margin, margin, margin, margin);
        layout.addView(cancel, button);
        setContentView(layout);
        if (!permitted()) requestPermissions(new String[]{Manifest.permission.CAMERA}, 1);
    }

    private boolean permitted() {
        return checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED;
    }
    @Override public void onRequestPermissionsResult(int request, String[] names, int[] grants) {
        super.onRequestPermissionsResult(request, names, grants);
        if (request != 1) return;
        if (permitted()) openIfReady();
        else fail("Для сканирования нужен доступ к камере");
    }
    @Override protected void onResume() {
        super.onResume();
        resumed = true;
        openIfReady();
    }
    @Override protected void onPause() {
        resumed = false;
        closeCamera();
        super.onPause();
    }
    @Override public void surfaceCreated(SurfaceHolder holder) { openIfReady(); }
    @Override public void surfaceChanged(SurfaceHolder h, int format, int w, int height) { openIfReady(); }
    @Override public void surfaceDestroyed(SurfaceHolder holder) { closeCamera(); }

    private void closeCamera() {
        Session previous = active;
        active = null;
        if (previous != null) previous.close();
    }
    private void fail(String message) {
        if (isFinishing()) return;
        Toast.makeText(this, message, Toast.LENGTH_LONG).show();
        closeCamera();
        finish();
    }

    // Use a resolution supported for both outputs. Prefer the rear camera
    // and a moderate preview so recognition needs no JPEG or RGB conversion.
    private void selectCamera(CameraManager manager) throws CameraAccessException {
        for (String id : manager.getCameraIdList()) {
            CameraCharacteristics info = manager.getCameraCharacteristics(id);
            StreamConfigurationMap map = info.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP);
            if (map == null) continue;
            Size[] video = map.getOutputSizes(SurfaceHolder.class);
            Size[] yuv = map.getOutputSizes(ImageFormat.YUV_420_888);
            if (video == null || yuv == null) continue;
            Size best = null;
            int distance = Integer.MAX_VALUE;
            for (Size s : yuv) {
                int w = s.getWidth(), h = s.getHeight();
                if (w > 1920 || h > 1080 || !Arrays.asList(video).contains(s)) continue;
                int cost = Math.abs(w - 960) + Math.abs(h - 720);
                if (cost < distance) { best = s; distance = cost; }
            }
            if (best == null) continue;
            cameraId = id;
            size = best;
            Integer sensor = info.get(CameraCharacteristics.SENSOR_ORIENTATION);
            int screen = getWindowManager().getDefaultDisplay().getRotation() * 90;
            rotated = sensor != null && (sensor + screen) % 180 != 0;
            if (Integer.valueOf(CameraCharacteristics.LENS_FACING_BACK)
                    .equals(info.get(CameraCharacteristics.LENS_FACING))) break;
        }
    }

    private void fitPreview() {
        if (size == null || stage.getWidth() == 0 || stage.getHeight() == 0) return;
        int w = rotated ? size.getHeight() : size.getWidth();
        int h = rotated ? size.getWidth() : size.getHeight();
        float scale = Math.min(stage.getWidth() / (float) w, stage.getHeight() / (float) h);
        preview.setLayoutParams(new FrameLayout.LayoutParams(
            Math.round(w * scale), Math.round(h * scale), Gravity.CENTER));
    }
    private void openIfReady() {
        SurfaceHolder holder = preview.getHolder();
        if (!resumed || isFinishing() || active != null || !permitted()
                || !holder.getSurface().isValid()) return;
        try {
            CameraManager manager = getSystemService(CameraManager.class);
            if (cameraId == null) {
                selectCamera(manager);
                if (cameraId == null) { fail("Камера недоступна"); return; }
                fitPreview();
                holder.setFixedSize(size.getWidth(), size.getHeight());
            }
            // Wait for surfaceChanged after requesting the camera output size.
            if (holder.getSurfaceFrame().width() != size.getWidth()
                    || holder.getSurfaceFrame().height() != size.getHeight()) return;
            active = new Session();
            manager.openCamera(cameraId, active, null);
        } catch (CameraAccessException | RuntimeException e) {
            fail("Не удалось открыть камеру");
        }
    }

    // Camera state and lifecycle transitions are serialized on the UI looper.
    // Only the dedicated worker touches images, including closing the reader.
    private final class Session extends CameraDevice.StateCallback {
        private CameraDevice device;
        private ImageReader reader;
        private Handler worker;
        private byte[] luma;
        private long nextFrame;

        @Override public void onOpened(CameraDevice camera) {
            if (this != active) { camera.close(); return; }
            device = camera;
            try {
                reader = ImageReader.newInstance(size.getWidth(), size.getHeight(),
                    ImageFormat.YUV_420_888, 3);
                HandlerThread thread = new HandlerThread("huginn-qr");
                thread.start();
                worker = new Handler(thread.getLooper());
                reader.setOnImageAvailableListener(this::read, worker);
                Surface display = preview.getHolder().getSurface();
                Surface analysis = reader.getSurface();
                CaptureRequest.Builder request = camera.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW);
                request.addTarget(display);
                request.addTarget(analysis);
                camera.createCaptureSession(Arrays.asList(display, analysis),
                    new CameraCaptureSession.StateCallback() {
                        @Override public void onConfigured(CameraCaptureSession session) {
                            if (Session.this != active) { session.close(); return; }
                            try {
                                session.setRepeatingRequest(request.build(), null, null);
                            } catch (CameraAccessException | RuntimeException e) { unavailable(); }
                        }
                        @Override public void onConfigureFailed(CameraCaptureSession session) {
                            unavailable();
                        }
                    }, null);
            } catch (CameraAccessException | RuntimeException e) { unavailable(); }
        }
        @Override public void onDisconnected(CameraDevice camera) { camera.close(); unavailable(); }
        @Override public void onError(CameraDevice camera, int error) { camera.close(); unavailable(); }
        private void unavailable() {
            if (this == active) fail("Камера недоступна");
        }
        private void close() {
            if (device != null) device.close();
            if (reader == null) return;
            reader.setOnImageAvailableListener(null, null);
            if (worker == null) reader.close();
            else {
                worker.post(reader::close);
                worker.getLooper().quitSafely();
            }
        }

        private void read(ImageReader source) {
            try (Image image = source.acquireLatestImage()) {
                long now = SystemClock.elapsedRealtime();
                if (image == null || now < nextFrame) return;
                nextFrame = now + 180;
                Image.Plane y = image.getPlanes()[0];
                int w = image.getWidth(), h = image.getHeight(), stride = y.getRowStride();
                if (y.getPixelStride() != 1 || stride < w) return;
                if (luma == null || luma.length != w * h) luma = new byte[w * h];
                ByteBuffer buffer = y.getBuffer();
                int start = buffer.position();
                for (int row = 0; row < h; row++) {
                    buffer.position(start + row * stride);
                    buffer.get(luma, row * w, w);
                }
                String text = decode(luma, w, h);
                if (text == null) return;
                nextFrame = Long.MAX_VALUE;
                runOnUiThread(() -> {
                    if (this != active || isFinishing()) return;
                    setResult(RESULT_OK, new Intent().putExtra("text", text));
                    closeCamera();
                    finish();
                });
            } catch (RuntimeException e) {
                runOnUiThread(this::unavailable);
            }
        }
    }
}
