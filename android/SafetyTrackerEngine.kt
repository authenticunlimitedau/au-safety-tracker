package com.authenticunlimitedau.auos.core

import java.time.Duration
import java.time.Instant
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt

enum class BeaconSortBy { FARTHEST, CLOSEST, OLDEST, NEWEST, NAME }
enum class CheckInPreset { ALL_CLEAR, AT_GATE, DELAYED, SOS }

data class BaseCamp(
    val name: String = "Main Lodge",
    val lat: Double = 36.6762,
    val lon: Double = -79.8595,
    val overdueMinutes: Long = 45,
)

data class Beacon(
    val id: String,
    val name: String,
    val source: String,
    val lat: Double,
    val lon: Double,
    val lastSeenIso: String,
    val note: String = "",
)

data class EnrichedBeacon(
    val beacon: Beacon,
    val distanceMiles: Double,
    val ageMinutes: Long,
    val overdue: Boolean,
)

data class FieldMessage(
    val id: String,
    val preset: CheckInPreset,
    val author: String,
    val lat: Double,
    val lon: Double,
    val timestampIso: String,
    val note: String,
    val synced: Boolean = false,
)

object SafetyTrackerEngine {
    val demoBeacons: List<Beacon> = listOf(
        Beacon("BCN-01", "Ridgeway North (Meshtastic)", "meshtastic", 36.6981, -79.8742, "2026-12-29T17:10:00Z", "Timberline gate check"),
        Beacon("BCN-02", "Martinsville Trailhead (APRS)", "aprs", 36.6915, -79.8725, "2026-12-29T16:15:00Z", "Mobile relay vehicle"),
        Beacon("BCN-03", "Creek Crossing (Garmin inReach)", "inreach-kml", 36.6805, -79.8521, "2026-12-29T17:55:00Z", "Waterline inspection"),
        Beacon("BCN-04", "South Barn (Manual FRS)", "manual-frs", 36.6740, -79.8612, "2026-12-29T18:02:00Z", "Channel 7 quiet"),
    )

    fun haversineMiles(lat1: Double, lon1: Double, lat2: Double, lon2: Double): Double {
        val r = 3958.7613
        val dLat = Math.toRadians(lat2 - lat1)
        val dLon = Math.toRadians(lon2 - lon1)
        val a = sin(dLat / 2).pow(2) + cos(Math.toRadians(lat1)) * cos(Math.toRadians(lat2)) * sin(dLon / 2).pow(2)
        val miles = r * 2.0 * atan2(sqrt(a), sqrt(1.0 - a))
        return (miles * 100.0).roundToInt() / 100.0
    }

    fun enrichBeacons(
        beacons: List<Beacon>,
        baseCamp: BaseCamp,
        now: Instant = Instant.now(),
        sortBy: BeaconSortBy = BeaconSortBy.FARTHEST,
    ): List<EnrichedBeacon> {
        val enriched = beacons.map { b ->
            val seen = runCatching { Instant.parse(b.lastSeenIso) }.getOrNull()
            val age = if (seen != null) maxOf(0L, Duration.between(seen, now).toMinutes()) else 9999L
            val dist = haversineMiles(baseCamp.lat, baseCamp.lon, b.lat, b.lon)
            EnrichedBeacon(b, dist, age, age >= baseCamp.overdueMinutes)
        }
        return when (sortBy) {
            BeaconSortBy.FARTHEST -> enriched.sortedWith(compareByDescending<EnrichedBeacon> { it.distanceMiles }.thenBy { it.beacon.name })
            BeaconSortBy.CLOSEST -> enriched.sortedWith(compareBy<EnrichedBeacon> { it.distanceMiles }.thenBy { it.beacon.name })
            BeaconSortBy.OLDEST -> enriched.sortedWith(compareByDescending<EnrichedBeacon> { it.ageMinutes }.thenBy { it.beacon.name })
            BeaconSortBy.NEWEST -> enriched.sortedWith(compareBy<EnrichedBeacon> { it.ageMinutes }.thenBy { it.beacon.name })
            BeaconSortBy.NAME -> enriched.sortedBy { it.beacon.name }
        }
    }

    fun countOverdue(beacons: List<EnrichedBeacon>): Int = beacons.count { it.overdue }

    private fun escapeXml(s: String): String = s
        .replace("&", "&amp;")
        .replace("<", "&lt;")
        .replace(">", "&gt;")
        .replace("\"", "&quot;")
        .replace("'", "&apos;")

    fun exportCotXml(beacons: List<Beacon>, now: Instant = Instant.now()): String {
        val stale = now.plusSeconds(15 * 60).toString()
        val events = beacons.joinToString("\n") { b ->
            val time = runCatching { Instant.parse(b.lastSeenIso).toString() }.getOrElse { now.toString() }
            val uid = escapeXml("AUOS-${b.id}")
            val callsign = escapeXml(b.name)
            val remarks = escapeXml(SecretSanitizer.sanitize("${b.source}${if (b.note.isNotBlank()) " — ${b.note}" else ""}"))
            """
            |  <event version="2.0" uid="$uid" type="a-f-G-U-C" how="m-g" time="$time" start="$time" stale="$stale">
            |    <point lat="${"%.6f".format(b.lat)}" lon="${"%.6f".format(b.lon)}" hae="0.0" ce="10.0" le="10.0"/>
            |    <detail>
            |      <contact callsign="$callsign"/>
            |      <remarks>$remarks</remarks>
            |    </detail>
            |  </event>
            """.trimMargin()
        }
        return "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<events>\n$events\n</events>\n"
    }

    fun buildNwsAlertsUrl(lat: Double, lon: Double): String {
        require(lat in -90.0..90.0) { "Latitude out of bounds" }
        require(lon in -180.0..180.0) { "Longitude out of bounds" }
        return "https://api.weather.gov/alerts/active?point=${"%.4f".format(lat)},${"%.4f".format(lon)}"
    }
}
