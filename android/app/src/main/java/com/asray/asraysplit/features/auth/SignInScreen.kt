package com.asray.asraysplit.features.auth

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.MarkEmailUnread
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Text
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.asray.asraysplit.R
import com.asray.asraysplit.app.AppConfig
import com.asray.asraysplit.app.AppModel
import com.asray.asraysplit.core.support.AppError
import com.asray.asraysplit.core.support.asAppError
import com.asray.asraysplit.data.EmailCodePurpose
import com.asray.asraysplit.data.SignUpOutcome
import com.asray.asraysplit.ui.components.PrimaryButton
import com.asray.asraysplit.ui.components.SecondaryButton
import com.asray.asraysplit.ui.components.Toast
import com.asray.asraysplit.ui.theme.IosType
import com.asray.asraysplit.ui.theme.Theme
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

object PasswordRules {
    const val MINIMUM_LENGTH = 8
    fun problem(password: String): String? = when {
        password.length < MINIMUM_LENGTH -> "Use at least $MINIMUM_LENGTH characters."
        !password.any { it.isLetter() } || !password.any { it.isDigit() } -> "Include both letters and numbers."
        else -> null
    }
    fun isPlausibleEmail(email: String): Boolean {
        val parts = email.split("@")
        return parts.size == 2 && parts[0].isNotEmpty() && parts[1].contains(".") && !email.contains(" ")
    }
}

@Composable
fun AppMark(size: androidx.compose.ui.unit.Dp) {
    Image(painterResource(R.drawable.app_mark), null, modifier = Modifier.size(size).clip(RoundedCornerShape(size * 0.225f)))
}

@Composable
fun SignInScreen(app: AppModel) {
    val c = Theme.colors
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val supportsAccounts = app.supabase != null
    var googleWorking by remember { mutableStateOf(false) }
    Box(Modifier.fillMaxSize().background(c.canvas)) {
        Column(
            Modifier.fillMaxSize().verticalScroll(rememberScrollState()).statusBarsPadding().padding(24.dp).widthIn(max = 520.dp).align(Alignment.TopCenter),
            horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(28.dp),
        ) {
            Spacer(Modifier.height(60.dp))
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(14.dp), modifier = Modifier.padding(bottom = 12.dp)) {
                AppMark(72.dp)
                Text("AsraySplit", style = IosType.title1, color = c.label)
            }
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
                if (supportsAccounts) {
                    GoogleButton(working = googleWorking) {
                        scope.launch {
                            googleWorking = true
                            try {
                                GoogleSignIn.request(context)?.let { app.supabase!!.signInWithGoogle(it.idToken, it.rawNonce) }
                            } catch (t: Throwable) { app.report(t) }
                            googleWorking = false
                        }
                    }
                    Text("or", style = IosType.footnote, color = c.secondaryLabel, modifier = Modifier.padding(vertical = 2.dp))
                    EmailPasswordForm(app)
                }
                if (supportsAccounts) {
                    SecondaryButton("Explore the demo trip", Modifier.fillMaxWidth().testTag("demoButton")) { app.enterDemoMode() }
                } else {
                    PrimaryButton("Explore the demo trip", Modifier.testTag("demoButton")) { app.enterDemoMode() }
                }
                Text("Demo data stays on this phone and is never uploaded.", style = IosType.footnote, color = c.secondaryLabel, textAlign = TextAlign.Center)
            }
            LegalLinks()
        }
    }
}

@Composable
private fun GoogleButton(working: Boolean, onClick: () -> Unit) {
    val c = Theme.colors
    Row(
        Modifier.fillMaxWidth().height(50.dp).clip(RoundedCornerShape(16.dp)).background(c.surface)
            .border(BorderStroke(1.dp, if (c.isDark) Color.White else Color.Black), RoundedCornerShape(16.dp))
            .clickable(enabled = !working, onClick = onClick).testTag("googleButton"),
        horizontalArrangement = Arrangement.Center, verticalAlignment = Alignment.CenterVertically,
    ) {
        if (working) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
        else {
            Text("G", fontSize = 20.sp, fontWeight = FontWeight.Bold, color = Color(0xFF4285F4))
            Spacer(Modifier.size(10.dp))
            Text("Continue with Google", style = IosType.headline.copy(fontSize = 19.sp, fontWeight = FontWeight.Medium), color = c.label)
        }
    }
}

@Composable
fun LegalLinks() {
    val c = Theme.colors
    val context = LocalContext.current
    Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
        listOf("Privacy" to AppConfig.privacyUrl, "Terms" to AppConfig.termsUrl, "Support" to AppConfig.supportUrl).forEach { (title, url) ->
            Text(title, style = IosType.footnote, color = c.brand, modifier = Modifier.clickable { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url))) })
        }
    }
}

@Composable
fun IosTextField(
    value: String, onValueChange: (String) -> Unit, placeholder: String, modifier: Modifier = Modifier,
    keyboardType: KeyboardType = KeyboardType.Text, password: Boolean = false, imeAction: ImeAction = ImeAction.Next,
    onDone: (() -> Unit)? = null, textStyle: androidx.compose.ui.text.TextStyle = IosType.body,
) {
    val c = Theme.colors
    TextField(
        value, onValueChange, modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)),
        placeholder = { Text(placeholder, style = textStyle, color = c.tertiaryLabel) }, singleLine = true, textStyle = textStyle.copy(color = c.label),
        visualTransformation = if (password) PasswordVisualTransformation() else androidx.compose.ui.text.input.VisualTransformation.None,
        keyboardOptions = KeyboardOptions(keyboardType = if (password) KeyboardType.Password else keyboardType, imeAction = imeAction),
        keyboardActions = KeyboardActions(onDone = { onDone?.invoke() }, onGo = { onDone?.invoke() }),
        colors = TextFieldDefaults.colors(
            focusedContainerColor = c.surface, unfocusedContainerColor = c.surface, focusedIndicatorColor = Color.Transparent,
            unfocusedIndicatorColor = Color.Transparent, cursorColor = c.brand,
        ),
    )
}

private sealed interface Step {
    val email: String
    data class Confirm(override val email: String) : Step
    data class Reset(override val email: String) : Step
}

@Composable
fun EmailPasswordForm(app: AppModel) {
    val c = Theme.colors
    val scope = rememberCoroutineScope()
    var signUp by remember { mutableStateOf(false) }
    var email by remember { mutableStateOf("") }
    var password by remember { mutableStateOf("") }
    var working by remember { mutableStateOf(false) }
    var step by remember { mutableStateOf<Step?>(null) }
    val trimmed = email.trim()
    val canSubmit = PasswordRules.isPlausibleEmail(trimmed) && !working && (if (signUp) PasswordRules.problem(password) == null else password.isNotEmpty())
    val auth = app.supabase ?: return

    step?.let { current ->
        EmailCodeStep(app, current, onBack = { step = null }, onSignedIn = { password = "" })
        return
    }

    fun submit() = scope.launch {
        working = true
        try {
            if (signUp) {
                if (auth.signUp(trimmed, password) == SignUpOutcome.CONFIRM_EMAIL) { signUp = false; step = Step.Confirm(trimmed) }
            } else auth.signIn(trimmed, password)
        } catch (t: Throwable) {
            // Signed up earlier but never confirmed: send a fresh code and ask for it, instead of a dead end.
            val error = t.asAppError
            if (error is AppError.Validation && error.code == "email_not_confirmed") {
                runCatching { auth.resendConfirmation(trimmed) }
                step = Step.Confirm(trimmed)
            } else app.report(error)
        }
        working = false
    }

    Column(verticalArrangement = Arrangement.spacedBy(12.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().testTag("authMode")) {
            listOf(false to "Sign in", true to "Create account").forEachIndexed { i, (value, title) ->
                SegmentedButton(selected = signUp == value, onClick = { signUp = value }, shape = SegmentedButtonDefaults.itemShape(i, 2),
                    colors = SegmentedButtonDefaults.colors(activeContainerColor = c.surface, inactiveContainerColor = c.surfaceRaised, activeContentColor = c.label, inactiveContentColor = c.label),
                    icon = {}) { Text(title, style = IosType.footnote.copy(fontWeight = FontWeight.SemiBold)) }
            }
        }
        IosTextField(email, { email = it }, "Email address", Modifier.testTag("emailField"), keyboardType = KeyboardType.Email)
        IosTextField(password, { password = it }, if (signUp) "Create a password" else "Password", Modifier.testTag("passwordField"), password = true,
            imeAction = ImeAction.Go, onDone = { if (canSubmit) submit() })
        if (signUp && password.isNotEmpty()) PasswordRules.problem(password)?.let {
            Text(it, style = IosType.footnote, color = c.secondaryLabel, modifier = Modifier.fillMaxWidth())
        }
        PrimaryButton(if (working) "…" else if (signUp) "Create account" else "Sign in", Modifier.testTag("authSubmit"), enabled = canSubmit) { submit() }
        if (!signUp) Text("Forgot password?", style = IosType.footnote, color = c.brand, modifier = Modifier.clickable(enabled = !working) {
            if (!PasswordRules.isPlausibleEmail(trimmed)) { app.presentedError.value = AppError.Validation("invalid_email", null); return@clickable }
            scope.launch {
                working = true
                try { auth.sendPasswordReset(trimmed); step = Step.Reset(trimmed) } catch (t: Throwable) { app.report(t) }
                working = false
            }
        })
    }
}

/** "Check your email": the code from a confirmation or reset email (6–10 digits). */
@Composable
private fun EmailCodeStep(app: AppModel, step: Step, onBack: () -> Unit, onSignedIn: () -> Unit) {
    val c = Theme.colors
    val auth = app.supabase ?: return
    val scope = rememberCoroutineScope()
    val isReset = step is Step.Reset
    var code by remember { mutableStateOf("") }
    var newPassword by remember { mutableStateOf("") }
    var working by remember { mutableStateOf(false) }
    var resendAt by remember { mutableLongStateOf(System.currentTimeMillis() + 60_000) }
    var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(Unit) { while (true) { now = System.currentTimeMillis(); delay(1000) } }
    val digits = code.filter { it.isDigit() }
    val canSubmit = digits.length in 6..10 && !working && (!isReset || PasswordRules.problem(newPassword) == null)
    val wait = ((resendAt - now + 999) / 1000).toInt()

    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.testTag("authNotice")) {
            Icon(Icons.Default.MarkEmailUnread, null, tint = c.brand)
            Text(if (isReset) "Enter the code we emailed to ${step.email}, then choose a new password."
                 else "Enter the code we emailed to ${step.email} to finish creating your account.", style = IosType.subheadline, color = c.brand)
        }
        IosTextField(code, { code = it.take(12) }, "8-digit code", Modifier.testTag("emailCodeField"), keyboardType = KeyboardType.NumberPassword, textStyle = IosType.title3)
        if (isReset) {
            IosTextField(newPassword, { newPassword = it }, "New password", Modifier.testTag("newPasswordField"), password = true)
            if (newPassword.isNotEmpty()) PasswordRules.problem(newPassword)?.let { Text(it, style = IosType.footnote, color = c.secondaryLabel) }
        }
        PrimaryButton(if (isReset) "Set new password" else "Confirm email", Modifier.testTag("emailCodeSubmit"), enabled = canSubmit) {
            scope.launch {
                working = true
                try {
                    auth.verifyEmailCode(digits, step.email, if (isReset) EmailCodePurpose.PASSWORD_RESET else EmailCodePurpose.SIGN_UP)
                    if (isReset) try { auth.updatePassword(newPassword); app.show(Toast("Password updated")) } catch (t: Throwable) { app.report(t) }
                    onSignedIn()
                } catch (t: Throwable) { app.report(t) }
                working = false
            }
        }
        Row(Modifier.fillMaxWidth()) {
            Text("Back", style = IosType.footnote, color = c.brand, modifier = Modifier.clickable(onClick = onBack))
            Spacer(Modifier.weight(1f))
            Text(if (wait > 0) "Send a new code in ${wait}s" else "Send a new code", style = IosType.footnote,
                color = if (wait > 0 || working) c.tertiaryLabel else c.brand,
                modifier = Modifier.testTag("resendCode").clickable(enabled = wait <= 0 && !working) {
                    scope.launch {
                        working = true
                        try {
                            if (isReset) auth.sendPasswordReset(step.email) else auth.resendConfirmation(step.email)
                            resendAt = System.currentTimeMillis() + 60_000; code = ""
                            app.show(Toast("New code sent"))
                        } catch (t: Throwable) { app.report(t) }
                        working = false
                    }
                })
        }
        Text("Can’t find it? Check junk or spam. The email also has a link, which works if you open it on this phone.", style = IosType.footnote, color = c.secondaryLabel)
    }
}
