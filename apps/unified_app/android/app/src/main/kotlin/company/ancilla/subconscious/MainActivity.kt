package company.ancilla.subconscious

import android.content.Context
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor

/**
 * The app's one activity.
 *
 * Its Flutter engine is kept in [FlutterEngineCache] and is not destroyed with
 * the activity, so the app keeps running behind the floating voice button
 * (which records, transcribes and sends from this engine) after the user
 * closes the activity. Reopening the app reattaches to the same engine.
 */
class MainActivity : FlutterActivity() {
    override fun provideFlutterEngine(context: Context): FlutterEngine =
        obtainMainEngine(context.applicationContext)

    override fun shouldDestroyEngineWithHost(): Boolean = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        VoiceOverlayBridge.attachActivity(this)
        AutomationBridge.attachActivity(this)
    }

    override fun onDestroy() {
        VoiceOverlayBridge.detachActivity(this)
        AutomationBridge.detachActivity(this)
        super.onDestroy()
    }

    companion object {
        private const val ENGINE_ID = "main"

        fun obtainMainEngine(context: Context): FlutterEngine {
            FlutterEngineCache.getInstance().get(ENGINE_ID)?.let { return it }
            // Registers every plugin, as a host-created engine would.
            val engine = FlutterEngine(context)
            VoiceOverlayBridge.attachMainEngine(engine, context)
            AutomationBridge.attachMainEngine(engine, context)
            engine.dartExecutor.executeDartEntrypoint(
                DartExecutor.DartEntrypoint.createDefault(),
            )
            FlutterEngineCache.getInstance().put(ENGINE_ID, engine)
            return engine
        }
    }
}
