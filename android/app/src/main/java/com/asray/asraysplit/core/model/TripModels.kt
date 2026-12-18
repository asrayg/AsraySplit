package com.asray.asraysplit.core.model

import com.asray.asraysplit.core.money.CurrencyCode
import com.asray.asraysplit.core.money.Money
import com.asray.asraysplit.core.support.Day
import com.asray.asraysplit.core.support.Id
import com.asray.asraysplit.core.support.Timestamp
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.ZoneOffset
import java.util.UUID

typealias TripID = UUID
typealias ParticipantID = UUID
typealias UserID = UUID

@Serializable
data class Profile(
    val id: Id,
    @SerialName("display_name") val displayName: String,
    @SerialName("avatar_emoji") val avatarEmoji: String? = null,
    @SerialName("default_currency") val defaultCurrency: CurrencyCode = CurrencyCode.USD,
    @SerialName("onboarded_at") val onboardedAt: Timestamp? = null,
)

@Serializable
enum class TripRole(val rank: Int, val title: String) {
    @SerialName("owner") OWNER(3, "Owner"),
    @SerialName("admin") ADMIN(2, "Admin"),
    @SerialName("member") MEMBER(1, "Member");

    val rawValue: String get() = name.lowercase()
}

@Serializable
enum class MemberStatus { @SerialName("active") ACTIVE, @SerialName("left") LEFT, @SerialName("removed") REMOVED }

@Serializable
data class Participant(
    val id: Id,
    @SerialName("trip_id") val tripId: Id,
    @SerialName("display_name") val displayName: String,
    @SerialName("user_id") val userId: Id? = null,
    @SerialName("archived_at") val archivedAt: Timestamp? = null,
) {
    val isGuest: Boolean get() = userId == null
}

@Serializable
data class TripMember(
    @SerialName("trip_id") val tripId: Id,
    @SerialName("user_id") val userId: Id,
    @SerialName("participant_id") val participantId: Id,
    val role: TripRole,
    val status: MemberStatus,
    @SerialName("joined_at") val joinedAt: Timestamp,
)

@Serializable
data class Trip(
    val id: Id,
    @SerialName("owner_id") val ownerId: Id? = null,
    val name: String,
    val emoji: String = "✈️",
    /** Storage path of the trip's photo icon in the `trip-icons` bucket; null shows [emoji]. */
    @SerialName("icon_path") val iconPath: String? = null,
    @SerialName("color_hex") val colorHex: String = "23C58A",
    @SerialName("start_date") val startDate: Day? = null,
    @SerialName("end_date") val endDate: Day? = null,
    val timezone: String = "UTC",
    @SerialName("base_currency") val baseCurrency: CurrencyCode,
    @SerialName("budget_minor") val budgetMinor: Long? = null,
    val revision: Int = 1,
    @SerialName("archived_at") val archivedAt: Timestamp? = null,
    @SerialName("created_at") val createdAt: Timestamp,
    @SerialName("updated_at") val updatedAt: Timestamp,
    @SerialName("my_role") val myRole: TripRole? = null,
    val participants: List<Participant> = emptyList(),
    val members: List<TripMember> = emptyList(),
    /** Home-screen icon the leader picked (an iOS `AppIconChoice` raw value); Android shows it in-app. */
    @SerialName("app_icon") val appIcon: String? = null,
    /** Set a week before trip photos are removed (14 days after the trip ends); null until then. */
    @SerialName("photos_expire_at") val photosExpireAt: Timestamp? = null,
    @SerialName("photos_purged_at") val photosPurgedAt: Timestamp? = null,
) {
    val isArchived get() = archivedAt != null
    val activeParticipants get() = participants.filter { it.archivedAt == null }
    val activeMembers get() = members.filter { it.status == MemberStatus.ACTIVE }
    val budget: Money? get() = budgetMinor?.let { Money(it, baseCurrency) }

    fun participant(id: ParticipantID?): Participant? = participants.firstOrNull { it.id == id }
    fun participantForUser(userId: UserID?): Participant? = userId?.let { uid -> participants.firstOrNull { it.userId == uid } }
    fun nameOf(id: ParticipantID?): String = participant(id)?.displayName ?: "Former traveler"
    fun canManage(role: TripRole = TripRole.ADMIN): Boolean = (myRole ?: TripRole.MEMBER).rank >= role.rank

    /** "You pay Maya" / "Sam pays you" / "Sam pays Maya". */
    fun transferSentence(from: ParticipantID, to: ParticipantID, me: ParticipantID?): String = when {
        from == me -> "You pay ${nameOf(to)}"
        to == me -> "${nameOf(from)} pays you"
        else -> "${nameOf(from)} pays ${nameOf(to)}"
    }

    fun isActive(today: LocalDate = LocalDate.now(ZoneOffset.UTC)): Boolean {
        val start = startDate ?: return false
        val end = endDate ?: return false
        return !today.isBefore(start) && !today.isAfter(end)
    }
}

data class TripDraft(
    val id: UUID = UUID.randomUUID(),
    val name: String = "",
    val emoji: String = "✈️",
    val colorHex: String = "23C58A",
    val startDate: LocalDate? = LocalDate.now(),
    val endDate: LocalDate? = LocalDate.now().plusDays(7),
    val timezone: String = ZoneId.systemDefault().id,
    val baseCurrency: CurrencyCode = CurrencyCode.deviceDefault(),
    val budgetMinor: Long? = null,
    val guestNames: List<String> = emptyList(),
) {
    val trimmedName get() = name.trim()
    val isValid: Boolean
        get() {
            if (trimmedName.isEmpty() || trimmedName.length > 80) return false
            if (startDate != null && endDate != null && endDate.isBefore(startDate)) return false
            return true
        }

    companion object {
        fun from(trip: Trip) = TripDraft(
            id = trip.id, name = trip.name, emoji = trip.emoji, colorHex = trip.colorHex, startDate = trip.startDate,
            endDate = trip.endDate, timezone = trip.timezone, baseCurrency = trip.baseCurrency, budgetMinor = trip.budgetMinor,
        )
    }
}

@Serializable
data class TripInvite(
    val id: Id,
    @SerialName("trip_id") val tripId: Id,
    val token: String,
    val code: String,
    val role: TripRole,
    @SerialName("expires_at") val expiresAt: Timestamp,
    @SerialName("max_uses") val maxUses: Int,
) {
    /** Formatted for reading aloud: ABCD-EFGH. */
    val displayCode: String get() = if (code.length == 8) "${code.take(4)}-${code.takeLast(4)}" else code
}

@Serializable
data class InvitePreview(
    @SerialName("trip_id") val tripId: Id,
    val name: String,
    val emoji: String = "✈️",
    @SerialName("start_date") val startDate: Day? = null,
    @SerialName("end_date") val endDate: Day? = null,
    @SerialName("base_currency") val baseCurrency: CurrencyCode,
    val role: TripRole = TripRole.MEMBER,
    @SerialName("expires_at") val expiresAt: Timestamp,
    @SerialName("invited_by") val invitedBy: String? = null,
    @SerialName("member_count") val memberCount: Int = 0,
    @SerialName("already_member") val alreadyMember: Boolean = false,
    val exhausted: Boolean = false,
    @SerialName("reserved_participant_id") val reservedParticipantId: Id? = null,
    @SerialName("claimable_participants") val claimableParticipants: List<Claimable> = emptyList(),
) {
    @Serializable
    data class Claimable(val id: Id, @SerialName("display_name") val displayName: String)
}

fun Instant.orEpoch(): Instant = this
