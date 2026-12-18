# kotlinx.serialization: keep generated serializers and companion lookups (models are decoded from Supabase JSON).
-keepattributes *Annotation*, InnerClasses, Signature, Exceptions, EnclosingMethod, RuntimeVisibleAnnotations
-dontnote kotlinx.serialization.**
-keepclassmembers class kotlinx.serialization.json.** { *** Companion; }
-keepclasseswithmembers class kotlinx.serialization.json.** { kotlinx.serialization.KSerializer serializer(...); }
-keep,includedescriptorclasses class com.asray.asraysplit.**$$serializer { *; }
-keepclassmembers class com.asray.asraysplit.** { *** Companion; }
-keepclasseswithmembers class com.asray.asraysplit.** { kotlinx.serialization.KSerializer serializer(...); }
-keepclassmembers @kotlinx.serialization.Serializable class com.asray.asraysplit.** { *; }
-keep @kotlinx.serialization.Serializable class com.asray.asraysplit.** { *; }

# Room entities/DAOs are generated; keep the database implementation.
-keep class * extends androidx.room.RoomDatabase { <init>(); }

# Ktor / supabase-kt use reflection-free code but reference optional JVM classes.
-dontwarn org.slf4j.**
-dontwarn io.ktor.**
-dontwarn java.lang.management.**
-dontwarn org.osmdroid.**
-dontwarn com.google.errorprone.annotations.**
-keep class io.ktor.client.engine.** { *; }

# osmdroid tile providers are loaded by name.
-keep class org.osmdroid.** { *; }

# Credential Manager / Google ID.
-keep class com.google.android.libraries.identity.googleid.** { *; }
-keep class androidx.credentials.playservices.** { *; }
