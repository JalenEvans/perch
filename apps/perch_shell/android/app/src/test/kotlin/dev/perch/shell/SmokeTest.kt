package dev.perch.shell

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Test

/** Placeholder that proves the JVM unit-test infrastructure (JUnit + org.json) works. */
class SmokeTest {
    @Test
    fun junitAndOrgJsonRun() {
        val json = JSONObject("""{"name":"perch"}""")
        assertEquals("perch", json.getString("name"))
    }
}
