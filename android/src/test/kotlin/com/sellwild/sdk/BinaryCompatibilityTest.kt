package com.sellwild.sdk

import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * Libraries and wrappers built against SDK 1.15 and older link by exact JVM signature. One more
 * optional parameter gives a method another signature, and those builds then throw
 * NoSuchMethodError. These are the signatures this SDK had and must keep.
 */
class BinaryCompatibilityTest {

    private val string = String::class.java
    private val int = Int::class.javaPrimitiveType!!
    private val any = Any::class.java

    /** The 17 fields a listing had before locationText. */
    private val listingFields: Array<Class<*>> = arrayOf(
        string, string, string, string, string, string, string, string, string,
        Boolean::class.javaPrimitiveType!!, List::class.java, string, string, string,
        SellwildUser::class.java, Double::class.javaObjectType, string,
    )
    private val marker = Class.forName("kotlin.jvm.internal.DefaultConstructorMarker")
    private val car = SellwildListing(
        id = "7",
        status = "1",
        title = "Car",
        dataSourceId = "31",
        remoteUrl = "https://www.dealer.example/?ad=1",
        locationText = "Austin, TX",
    )

    /** A call that leaves out every argument (a bit per argument), as Kotlin compiles it. */
    private fun allDefaults(count: Int) = (1 shl count) - 1

    private fun nulls(types: Array<Class<*>>): Array<Any?> =
        Array(types.size) { i -> if (types[i] == Boolean::class.javaPrimitiveType) false else null }

    /** The arguments of a listing with only an id, a status and a title. */
    private fun threeSet(): Array<Any?> = nulls(listingFields).also { a -> (0..2).forEach { a[it] = "$it" } }
    private val photos = emptyList<Any>()

    @Test
    fun `tapUrl with a partner code and a tag`() {
        val method = SellwildListing::class.java.getMethod("tapUrl", string, string)
        assertEquals("https://www.dealer.example/?ad=1", method.invoke(car, "acme", null))
        val withDefaults = SellwildListing::class.java
            .getMethod("tapUrl\$default", SellwildListing::class.java, string, string, int, any)
        assertEquals("https://www.dealer.example/?ad=1", withDefaults.invoke(null, car, "acme", null, 2, null))
    }

    @Test
    fun `a listing made without locationText`() {
        val plain = SellwildListing::class.java.getConstructor(*listingFields)
            .newInstance(*threeSet().also { it[10] = photos })
        assertEquals(SellwildListing(id = "0", status = "1", title = "2"), plain)
        val defaults = SellwildListing::class.java.getConstructor(*listingFields, int, marker)
        val arguments = threeSet()
        // All but the first three left out.
        val made = defaults.newInstance(*arguments, allDefaults(listingFields.size) - 7, null)
        assertEquals(SellwildListing(id = "0", status = "1", title = "2"), made)
    }

    @Test
    fun `copy without locationText, which keeps it`() {
        val type = SellwildListing::class.java
        val copy = type.getMethod("copy", *listingFields)
        val arguments = threeSet().also { it[10] = photos }
        assertEquals(
            SellwildListing(id = "0", status = "1", title = "2", locationText = "Austin, TX"),
            copy.invoke(car, *arguments),
        )
        val defaults = type.getMethod("copy\$default", type, *listingFields, int, any)
        val same = defaults.invoke(null, car, *nulls(listingFields), allDefaults(listingFields.size), null)
        assertEquals(car, same)
    }

    @Test
    fun `push of an event without attributes`() {
        val queue = CapturedEvents().queue
        val type = SellwildEventQueue::class.java
        type.getMethod("push", string, string, string).invoke(queue, "click", "listing", "7")
        type.getMethod("push\$default", type, string, string, string, int, any)
            .invoke(null, queue, "click", null, null, 6, null)
    }

    @Test
    fun `a localized integration without slices`() {
        val type = SellwildLocalizedListings.Integration::class.java
        val fields = arrayOf(string, string, string, int, string)
        val made = type.getConstructor(*fields).newInstance("s", "b", "t", 25, "TX")
        assertEquals(SellwildLocalizedListings.Integration("s", "b", "t", 25, "TX"), made)

        val numbered = SellwildLocalizedListings.Integration("s", "b", "t", 25, "TX", slices = 4)
        val copy = type.getMethod("copy", *fields).invoke(numbered, "s", "b", "t", 50, "TX")
        assertEquals(numbered.copy(frequency = 50), copy)
        val same = type.getMethod("copy\$default", type, *fields, int, any)
            .invoke(null, numbered, null, null, null, 0, null, allDefaults(fields.size), null)
        assertEquals(numbered, same)
    }
}
