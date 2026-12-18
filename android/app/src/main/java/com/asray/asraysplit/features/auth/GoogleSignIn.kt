package com.asray.asraysplit.features.auth

import android.content.Context
import androidx.credentials.CredentialManager
import androidx.credentials.CustomCredential
import androidx.credentials.GetCredentialRequest
import androidx.credentials.exceptions.GetCredentialCancellationException
import com.asray.asraysplit.app.AppConfig
import com.asray.asraysplit.core.support.AppError
import com.google.android.libraries.identity.googleid.GetSignInWithGoogleOption
import com.google.android.libraries.identity.googleid.GoogleIdTokenCredential
import java.security.MessageDigest
import java.security.SecureRandom

/**
 * Sign in with Google through Credential Manager. Google receives the SHA-256 of a random nonce; Supabase gets
 * the raw nonce with the ID token (`signInWithIdToken(provider = google)`) and checks they match.
 * Needs: a Web OAuth client (its ID is [AppConfig.googleWebClientId]) and an Android OAuth client for this
 * package + signing SHA-1, and the Google provider enabled in Supabase Auth with the web client ID.
 */
object GoogleSignIn {
    data class Result(val idToken: String, val rawNonce: String)

    fun randomNonce(length: Int = 32): String {
        val charset = "0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._"
        val random = SecureRandom()
        return (1..length).map { charset[random.nextInt(charset.length)] }.joinToString("")
    }

    fun sha256(input: String): String = MessageDigest.getInstance("SHA-256").digest(input.toByteArray()).joinToString("") { "%02x".format(it) }

    /** Returns null when the user cancels. */
    suspend fun request(activityContext: Context): Result? {
        if (AppConfig.googleWebClientId.isBlank()) throw AppError.NotConfigured
        val nonce = randomNonce()
        val option = GetSignInWithGoogleOption.Builder(serverClientId = AppConfig.googleWebClientId).setNonce(sha256(nonce)).build()
        val request = GetCredentialRequest.Builder().addCredentialOption(option).build()
        return try {
            val credential = CredentialManager.create(activityContext).getCredential(activityContext, request).credential
            if (credential is CustomCredential && credential.type == GoogleIdTokenCredential.TYPE_GOOGLE_ID_TOKEN_CREDENTIAL) {
                Result(GoogleIdTokenCredential.createFrom(credential.data).idToken, nonce)
            } else throw AppError.Unexpected("Google didn’t return a sign-in token.")
        } catch (e: GetCredentialCancellationException) {
            null
        }
    }
}
