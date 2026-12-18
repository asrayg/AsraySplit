package com.asray.asraysplit.core.model

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/**
 * Response of the `parse-payments` Edge Function (and the demo parser). This is untrusted AI output: ids, amounts and
 * currencies are kept as raw values here and validated against the trip before anything is shown or recorded.
 */
@Serializable
data class PaymentParseResult(
    val items: List<Item> = emptyList(),
    val unparsed: List<String> = emptyList(),
) {
    @Serializable
    data class Item(
        @SerialName("from_participant_id") val fromParticipantId: String? = null,
        @SerialName("to_participant_id") val toParticipantId: String? = null,
        @SerialName("amount_minor") val amountMinor: Long? = null,
        val currency: String? = null,
        val method: String? = null,
        val note: String? = null,
        @SerialName("source_text") val sourceText: String = "",
        val confidence: String = CONFIDENCE_LOW,
    )

    companion object {
        const val CONFIDENCE_HIGH = "high"
        const val CONFIDENCE_LOW = "low"
        /** Server-side limit on the text sent to `parse-payments`. */
        const val MAX_TEXT_LENGTH = 4000
    }
}
