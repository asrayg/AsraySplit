package com.asray.asraysplit.features.alarms

import android.app.KeyguardManager
import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Text
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.asray.asraysplit.core.model.AlarmPlanner
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle

/** Full-screen ring (over the lock screen): the alarm's name, its time, "I'm up" and snooze. */
class AlarmRingActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= 27) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
            getSystemService(KeyguardManager::class.java)?.requestDismissKeyguard(this, null)
        } else {
            @Suppress("DEPRECATION")
            window.addFlags(WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON)
        }
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        val ring = AlarmReceiver.ring(intent) ?: run { finish(); return }
        val followUp = intent.getIntExtra(AlarmReceiver.EXTRA_INDEX, 0) in 1..AlarmPlanner.followUps.size
        val time = ring.fireDate.atZone(ZoneId.systemDefault()).format(DateTimeFormatter.ofLocalizedTime(FormatStyle.SHORT))
        setContent {
            Column(Modifier.fillMaxSize().background(Color(0xFF0B1F17)).padding(28.dp), horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.Center) {
                Text("⏰", fontSize = 64.sp)
                Spacer(Modifier.height(12.dp))
                Text(time, color = Color.White, fontSize = 64.sp, fontWeight = FontWeight.SemiBold)
                Text(if (followUp) "Still asleep? ${ring.label}" else ring.label, color = Color.White, fontSize = 26.sp, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center)
                ring.note?.let { Text(it, color = Color(0xFFB8C7BF), fontSize = 17.sp, textAlign = TextAlign.Center, modifier = Modifier.padding(top = 8.dp)) }
                Spacer(Modifier.height(48.dp))
                Button({ AlarmReceiver.respond(this@AlarmRingActivity, AlarmReceiver.UP, ring); finish() },
                    Modifier.fillMaxWidth().height(64.dp).testTag("imUp"), shape = RoundedCornerShape(32.dp),
                    colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF23C58A), contentColor = Color.White)) {
                    Text("I’m up", fontSize = 22.sp, fontWeight = FontWeight.Bold)
                }
                Spacer(Modifier.height(14.dp))
                Button({ AlarmReceiver.respond(this@AlarmRingActivity, AlarmReceiver.SNOOZE, ring); finish() },
                    Modifier.fillMaxWidth().height(56.dp), shape = RoundedCornerShape(28.dp),
                    colors = ButtonDefaults.buttonColors(containerColor = Color(0x33FFFFFF), contentColor = Color.White)) {
                    Text("Snooze 5 min", fontSize = 18.sp, fontWeight = FontWeight.SemiBold)
                }
            }
        }
    }
}
