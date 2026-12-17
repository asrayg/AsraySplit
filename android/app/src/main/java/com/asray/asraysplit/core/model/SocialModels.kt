package com.asray.asraysplit.core.model

import com.asray.asraysplit.core.support.Id
import com.asray.asraysplit.core.support.Timestamp
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import java.net.URLEncoder
import java.time.Instant
import java.util.Locale
import java.util.UUID

/** One trip chat message. The id is created on the sending phone, so duplicates from several sources show once. */
@Serializable
data class ChatMessage(
    val id: Id,
    @SerialName("trip_id") val tripId: Id,
    @SerialName("sender_id") val senderId: Id? = null,
    @SerialName("sender_name") val senderName: String = "",
    val body: String,
    @SerialName("sent_at") val sentAt: Timestamp,
    @SerialName("created_at") val createdAt: Timestamp? = null,
    @SerialName("is_announcement") val isAnnouncement: Boolean? = null,
    @SerialName("edited_at") val editedAt: Timestamp? = null,
    @SerialName("deleted_at") val deletedAt: Timestamp? = null,
    @SerialName("reply_to") val replyTo: Id? = null,
    /** null = unknown (e.g. an edit response); keep whatever we already have. */
    val reactions: List<ChatReaction>? = null,
) {
    /** Newest change wins when the same message arrives from several places. */
    val version: Instant get() = listOfNotNull(sentAt, editedAt, deletedAt).maxOrNull() ?: sentAt

    /** Coordinates if this message is a location pin. */
    val pinnedCoordinate: Pair<Double, Double>?
        get() {
            if (!body.startsWith("📍")) return null
            val index = body.indexOf("ll=").takeIf { it >= 0 } ?: return null
            val rest = body.substring(index + 3).takeWhile { it != '&' && !it.isWhitespace() }
            val parts = rest.split(",").mapNotNull { it.toDoubleOrNull() }
            if (parts.size != 2 || parts[0] !in -90.0..90.0 || parts[1] !in -180.0..180.0) return null
            return parts[0] to parts[1]
        }

    val mapsUrl: String? get() = body.split("\n").lastOrNull()

    val photoId: UUID?
        get() {
            if (!body.startsWith("📷 Photo\n")) return null
            val line = body.split("\n").last()
            if (!line.startsWith(PHOTO_PREFIX)) return null
            return runCatching { UUID.fromString(line.removePrefix(PHOTO_PREFIX)) }.getOrNull()
        }

    companion object {
        const val MAX_LENGTH = 2000
        private const val PHOTO_PREFIX = "asraysplit://photo/"

        /** Location pins are ordinary messages whose body carries a maps link (same format as iOS). */
        fun locationBody(latitude: Double, longitude: Double, label: String): String {
            val q = URLEncoder.encode(label, "UTF-8").replace("+", "%20")
            return "📍 $label\nhttps://maps.apple.com/?ll=${"%.6f".format(Locale.US, latitude)},${"%.6f".format(Locale.US, longitude)}&q=$q"
        }

        fun photoBody(id: UUID) = "📷 Photo\n$PHOTO_PREFIX${id.toString().lowercase()}"
    }
}

@Serializable
data class ChatReaction(
    val emoji: String,
    @SerialName("user_id") val userId: Id,
    @SerialName("display_name") val displayName: String = "",
)

/** A member's last shared position. Coordinates are geographic degrees (not money), so Double is appropriate. */
@Serializable
data class MemberLocation(
    @SerialName("trip_id") val tripId: Id,
    @SerialName("user_id") val userId: Id,
    @SerialName("display_name") val displayName: String = "",
    val latitude: Double,
    val longitude: Double,
    @SerialName("accuracy_m") val accuracyM: Double? = null,
    @SerialName("recorded_at") val recordedAt: Timestamp,
)

/** One photo in a trip's shared album. */
@Serializable
data class TripPhoto(
    val id: Id,
    @SerialName("trip_id") val tripId: Id,
    @SerialName("uploader_id") val uploaderId: Id? = null,
    @SerialName("uploader_name") val uploaderName: String = "",
    val width: Int = 0,
    val height: Int = 0,
    @SerialName("byte_size") val byteSize: Int = 0,
    @SerialName("taken_at") val takenAt: Timestamp? = null,
    @SerialName("created_at") val createdAt: Timestamp? = null,
    @SerialName("folder_id") val folderId: Id? = null,
) {
    val objectPath get() = "${tripId.toString().lowercase()}/${id.toString().lowercase()}.jpg"
    val fullObjectPath get() = "${tripId.toString().lowercase()}/${id.toString().lowercase()}-full.jpg"
    val sortDate: Instant get() = takenAt ?: createdAt ?: Instant.EPOCH
    val uploadDate: Instant get() = createdAt ?: takenAt ?: Instant.EPOCH

    companion object {
        const val MAX_BYTES = 15 * 1024 * 1024
        const val MAX_DIMENSION = 2048
    }
}

@Serializable
data class PhotoFolder(
    val id: Id,
    @SerialName("trip_id") val tripId: Id,
    val name: String,
    @SerialName("created_at") val createdAt: Timestamp? = null,
) {
    companion object { const val MAX_NAME = 40 }
}

/** One stop in a day's plan. `time` is display text ("9:30 AM"), not a timestamp. */
@Serializable
data class ItineraryItem(
    val id: Id = UUID.randomUUID(),
    val time: String? = null,
    val title: String,
    val place: String? = null,
    val notes: String? = null,
    @SerialName("lat") val latitude: Double? = null,
    @SerialName("lng") val longitude: Double? = null,
) {
    val hasCoordinate get() = latitude != null && longitude != null
}

@Serializable
data class ItineraryDay(
    val id: Id = UUID.randomUUID(),
    /** Calendar day as `yyyy-MM-dd` (trip-local), or null for an undated section. */
    val date: String? = null,
    val title: String? = null,
    val items: List<ItineraryItem> = emptyList(),
) {
    val day: java.time.LocalDate? get() = date?.let { runCatching { java.time.LocalDate.parse(it) }.getOrNull() }
}

@Serializable
enum class ItinerarySourceKind(val raw: String) {
    @SerialName("google_doc") GOOGLE_DOC("google_doc"),
    @SerialName("pdf") PDF("pdf"),
    @SerialName("images") IMAGES("images"),
    @SerialName("text") TEXT("text"),
    @SerialName("manual") MANUAL("manual"),
}

@Serializable
data class TripItinerary(
    @SerialName("trip_id") val tripId: Id,
    val days: List<ItineraryDay> = emptyList(),
    @SerialName("source_kind") val sourceKind: ItinerarySourceKind? = null,
    @SerialName("source_ref") val sourceRef: String? = null,
    @SerialName("source_text") val sourceText: String? = null,
    val revision: Int = 0,
    @SerialName("updated_at") val updatedAt: Timestamp? = null,
) {
    companion object {
        fun empty(tripId: TripID) = TripItinerary(tripId = tripId)
    }
}

data class ItinerarySave(val tripId: TripID, val days: List<ItineraryDay>, val source: Source?) {
    data class Source(val kind: ItinerarySourceKind, val ref: String?, val text: String?)
}

object ItineraryLimits {
    const val MAX_DAYS = 90
    const val MAX_ITEMS_PER_DAY = 60
    const val MAX_TITLE = 200
    const val MAX_TIME = 20
    const val MAX_PLACE = 300
    const val MAX_NOTES = 2000
    const val MAX_SOURCE_TEXT = 200_000
}
