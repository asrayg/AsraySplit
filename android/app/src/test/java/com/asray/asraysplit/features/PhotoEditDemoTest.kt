package com.asray.asraysplit.features

import com.asray.asraysplit.core.support.JsonCoding
import com.asray.asraysplit.data.demo.DemoData
import com.asray.asraysplit.data.demo.InMemoryBackend
import com.asray.asraysplit.data.demo.InMemoryServer
import com.asray.asraysplit.features.photos.editor.Adjustment
import com.asray.asraysplit.features.photos.editor.AspectPreset
import com.asray.asraysplit.features.photos.editor.CropCorner
import com.asray.asraysplit.features.photos.editor.CropSettings
import com.asray.asraysplit.features.photos.editor.EditHistory
import com.asray.asraysplit.features.photos.editor.EditLook
import com.asray.asraysplit.features.photos.editor.ClassicLook
import com.asray.asraysplit.features.photos.editor.Ops
import com.asray.asraysplit.features.photos.editor.PhotoEdit
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PhotoEditTest {
    @Test fun cropPresetsRotateAndDrag() {
        var crop = CropSettings().setAspect(AspectPreset.SQUARE, 4000, 3000)
        assertEquals(0.75, crop.rect.w, 1e-9); assertEquals(1.0, crop.rect.h, 1e-9)
        crop = crop.rotate(true, 4000, 3000)
        assertEquals(1, crop.quarterTurns)
        assertEquals(1.0, crop.rect.w, 1e-9); assertEquals(0.75, crop.rect.h, 1e-9)
        val free = CropSettings().drag(CropCorner.BOTTOM_RIGHT, 0.02, 0.02, 100, 100)
        assertEquals(CropSettings.MIN_SIDE, free.rect.w, 1e-9)
        val moved = CropSettings(rect = com.asray.asraysplit.features.photos.editor.NRect(0.5, 0.5, 0.4, 0.4)).move(0.5, -1.0)
        assertEquals(0.6, moved.rect.x, 1e-9); assertEquals(0.0, moved.rect.y, 1e-9)
        assertTrue(CropSettings().flip().flip().isIdentity)
        assertEquals(1.0, CropSettings.straightenScale(0.0, 4.0, 3.0), 1e-9)
    }

    @Test fun adjustmentsClampAndHistoryUndoes() {
        var e = PhotoEdit().with(Adjustment.SHARPNESS, -0.5)
        assertTrue("sharpness only goes up", e.adjustments.isEmpty())
        e = e.with(Adjustment.EXPOSURE, 2.0)
        assertEquals(1.0, e[Adjustment.EXPOSURE], 0.0)
        val h = EditHistory()
        h.update(e); h.update(e.copy(look = EditLook.Classic(ClassicLook.NOIR))); h.commit()
        assertTrue(h.canUndo)
        h.undo(); assertTrue(h.current.isIdentity)
        h.redo(); assertEquals(EditLook.Classic(ClassicLook.NOIR), h.current.look)
        assertEquals(e.copy(look = EditLook.Classic(ClassicLook.NOIR)), JsonCoding.json.decodeFromString(PhotoEdit.serializer(), JsonCoding.json.encodeToString(PhotoEdit.serializer(), h.current)))
    }

    @Test fun monoRemovesColour() {
        val c = floatArrayOf(0.8f, 0.2f, 0.1f)
        Ops.controls(c, 0f, 1f, 0f)
        assertEquals(c[0], c[1], 1e-6f); assertEquals(c[1], c[2], 1e-6f)
    }
}

class DemoPersistenceTest {
    @Test fun snapshotRoundTripsTheDemoServer() = runTest {
        val demo = InMemoryBackend(); DemoData.seed(demo.server)
        val json = JsonCoding.json.encodeToString(InMemoryServer.Snapshot.serializer(), demo.server.snapshot())
        val restored = InMemoryBackend()
        restored.server.restore(JsonCoding.json.decodeFromString(InMemoryServer.Snapshot.serializer(), json))
        val trip = restored.fetchTrips().single()
        assertEquals("Lisbon Escape", trip.name)
        assertEquals(demo.fetchExpenses(trip.id, null, null, 100).expenses.size, restored.fetchExpenses(trip.id, null, null, 100).expenses.size)
        assertEquals(demo.fetchBalances(trip.id), restored.fetchBalances(trip.id))
        assertFalse(restored.listMessages(trip.id).isEmpty())
    }
}
