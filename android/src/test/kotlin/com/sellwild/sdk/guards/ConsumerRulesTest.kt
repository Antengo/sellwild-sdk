package com.sellwild.sdk.guards

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * The R8 rules every app that shrinks its code gets with the SDK. ExitReasons finds the SDK's
 * frames by name (FAILURES.md 18.2), so a renamed class would never be reported.
 */
class ConsumerRulesTest {

    private val rules = File("consumer-rules.pro").readLines().map { it.trim() }.filterNot { it.startsWith("#") }

    @Test
    fun `the SDK's class and method names are kept`() {
        assertTrue(rules.contains("-keepnames class com.sellwild.** { *; }"))
    }

    @Test
    fun `no rule changes how the rest of the app is built`() {
        val wholeApp = listOf("-keepattributes", "-dontobfuscate", "-dontoptimize", "-dontshrink", "-renamesource")
        assertFalse(rules.any { rule -> wholeApp.any(rule::startsWith) })
    }

    @Test
    fun `code the app does not use can still be removed`() {
        val keepsAll = listOf("-keep class com.sellwild", "-keep,")
        assertFalse(rules.any { rule -> keepsAll.any(rule::startsWith) })
    }
}
