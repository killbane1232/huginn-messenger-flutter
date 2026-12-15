package com.example.huginn_messenger

import android.content.Context
import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    override fun provideFlutterEngine(context: Context): FlutterEngine {
        MessengerRuntime.attach(this)
        return MessengerRuntime.ensure(context)
    }

    override fun shouldDestroyEngineWithHost(): Boolean = false

    @Deprecated("FlutterActivity dispatches plugin results through this callback")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (!DocumentExport.complete(this, requestCode, resultCode, data)) {
            super.onActivityResult(requestCode, resultCode, data)
        }
    }

    override fun onDestroy() {
        MessengerRuntime.detach(this)
        super.onDestroy()
    }
}
