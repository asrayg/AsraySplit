package com.asray.asraysplit.features.map

import androidx.compose.runtime.Composable
import com.asray.asraysplit.core.model.Trip
import com.asray.asraysplit.ui.components.NavBar

@Composable
fun MapTab(trip: Trip, onBack: () -> Unit) {
    NavBar(trip.name, onBack = onBack, backLabel = "Trips")
}
