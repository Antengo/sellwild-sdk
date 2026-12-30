package com.sellwild.sdk

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.util.jar.JarFile
import kotlin.metadata.KmClassifier
import kotlin.metadata.KmType
import kotlin.metadata.Visibility
import kotlin.metadata.isLocalClassName
import kotlin.metadata.jvm.KotlinClassMetadata
import kotlin.metadata.visibility

/**
 * The release build scrambles every name that proguard-rules.pro does not keep, so a public class
 * missing there is one an app cannot call, and an internal one listed there is readable for no
 * reason. The Kotlin compiler's own notes in each class say which is which: in bytecode both are
 * public.
 */
class PublicApiRulesTest {

    private val jar = File(SellwildSDK::class.java.protectionDomain.codeSource.location.toURI())

    /** Every class of the SDK, by name, as compiled for these tests. */
    private val compiled: Map<String, Class<*>> = JarFile(jar).use { classes ->
        classes.entries().toList().map { it.name }
            .filter { it.startsWith("com/sellwild/sdk/") && it.endsWith(".class") }
            .map { it.removeSuffix(".class").replace('/', '.') }
            .associateWith { Class.forName(it, false, javaClass.classLoader) }
    }

    private fun shown(visibility: Visibility) = visibility == Visibility.PUBLIC || visibility == Visibility.PROTECTED

    private fun notes(type: Class<*>): KotlinClassMetadata? =
        type.getAnnotation(Metadata::class.java)?.let { KotlinClassMetadata.readStrict(it) }

    /** Whether Kotlin or Java code in an app can name [type]. */
    private fun isPublic(type: Class<*>): Boolean {
        val outer = type.enclosingClass
        // The default bodies of an interface's methods: an app's own implementation calls them.
        if (outer != null && type.simpleName == "DefaultImpls") return isPublic(outer)
        return when (val kotlin = notes(type)) {
            is KotlinClassMetadata.Class ->
                shown(kotlin.kmClass.visibility) && (outer == null || isPublic(outer))
            is KotlinClassMetadata.FileFacade -> kotlin.kmPackage.run {
                functions.any { shown(it.visibility) } || properties.any { shown(it.visibility) }
            }
            else -> false
        }
    }

    @Test
    fun `the release build keeps the name of each public class, and of no other`() {
        val rule = Regex("""-keep class (com\.sellwild\.\S+) \{ public protected \*; }""")
        val kept = File("proguard-rules.pro").readLines()
            .mapNotNull { rule.matchEntire(it.trim())?.groupValues?.get(1) }
        assertTrue("${compiled.size} classes in $jar", compiled.size > 100)
        assertEquals(
            compiled.filterValues(::isPublic).keys.sorted().joinToString("\n"),
            kept.joinToString("\n"),
        )
    }

    /**
     * `private val x = object : Listener { }` has an unnamed class as its type. R8 takes the Kotlin
     * notes off that class, and then Kotlin 1.9 (React Native 0.74) crashes on the one that holds x.
     */
    @Test
    fun `no public class has a member whose type is an unnamed class`() {
        fun unnamed(type: KmType) = (type.classifier as? KmClassifier.Class)?.name?.isLocalClassName() == true
        val found = compiled.filterValues(::isPublic).flatMap { (name, type) ->
            val holder = when (val kotlin = notes(type)) {
                is KotlinClassMetadata.Class -> kotlin.kmClass
                is KotlinClassMetadata.FileFacade -> kotlin.kmPackage
                else -> return@flatMap emptyList()
            }
            holder.properties.filter { unnamed(it.returnType) }.map { "$name.${it.name}" } +
                holder.functions.filter { unnamed(it.returnType) }.map { "$name.${it.name}()" }
        }
        assertEquals("give these a type: `private val x: Listener = object : Listener`", "", found.joinToString("\n"))
    }
}
