package com.authenticunlimitedau.auos

import com.authenticunlimitedau.auos.core.BaseCamp
import com.authenticunlimitedau.auos.core.BeaconSortBy
import com.authenticunlimitedau.auos.core.PhoenixSlots
import com.authenticunlimitedau.auos.core.SafetyTrackerEngine
import com.authenticunlimitedau.auos.core.SecretSanitizer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant

class SafetyTrackerTest {
    private val now = Instant.parse("2026-12-29T18:10:00Z")

    @Test
    fun haversineAndSortingParity() {
        val base = BaseCamp()
        val farthest = SafetyTrackerEngine.enrichBeacons(SafetyTrackerEngine.demoBeacons, base, now, BeaconSortBy.FARTHEST)
        assertEquals("BCN-01", farthest.first().beacon.id)
        assertEquals(2, SafetyTrackerEngine.countOverdue(farthest))

        val oldest = SafetyTrackerEngine.enrichBeacons(SafetyTrackerEngine.demoBeacons, base, now, BeaconSortBy.OLDEST)
        assertEquals("BCN-02", oldest.first().beacon.id)
        assertTrue(oldest.first().overdue)
    }

    @Test
    fun cotXmlEscapesAndFormats() {
        val xml = SafetyTrackerEngine.exportCotXml(SafetyTrackerEngine.demoBeacons, now)
        assertTrue(xml.contains("""uid="AUOS-BCN-01""""))
        assertTrue(xml.contains("<point lat="))
    }

    @Test
    fun sanitizerRedactsSecrets() {
        val raw = "token=ghp_${"a".repeat(36)} ssn=123-45-6789"
        val clean = SecretSanitizer.sanitize(raw)
        assertFalse(clean.contains("ghp_"))
        assertFalse(clean.contains("123-45-6789"))
    }

    @Test
    fun phoenixSlotsStagePromoteRollback() {
        val init = PhoenixSlots.Snapshot(1, "v1", PhoenixSlots.sha256("v1"))
        val s1 = PhoenixSlots.stage(PhoenixSlots.SlotState(init), "v2")
        assertTrue(PhoenixSlots.promote(s1, userApproved = false).isFailure)
        val s2 = PhoenixSlots.promote(s1, userApproved = true).getOrThrow()
        assertEquals("v2", s2.slotA.payload)
        val s3 = PhoenixSlots.rollback(s2).getOrThrow()
        assertEquals("v1", s3.slotA.payload)
    }
}
