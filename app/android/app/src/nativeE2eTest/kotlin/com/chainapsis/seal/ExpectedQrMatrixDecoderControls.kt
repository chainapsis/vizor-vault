package com.chainapsis.seal

import java.nio.file.Files
import java.nio.file.Path

/** Focused host-JVM controls for matrix and decoded-text policy without loading JNI. */
internal object ExpectedQrMatrixDecoderControls {
    private data class Fixture(val expected: String, val size: Int, val modules: String)

    private fun fixture(path: Path): Fixture {
        val lines = Files.readAllLines(path).filter { it.isNotEmpty() && !it.startsWith("#") }
        check(lines.size == 3)
        return Fixture(lines[0], lines[1].toInt(), lines[2])
    }

    private fun rejected(name: String, action: () -> Unit) {
        val failure = try {
            action()
            null
        } catch (error: Exception) {
            error
        }
        check(failure is IllegalStateException) {
            "$name did not fail closed with a validation error"
        }
    }

    @JvmStatic
    fun main(args: Array<String>) {
        check(args.size == 1)
        val root = Path.of(args[0])
        val native = fixture(root.resolve("native-response-matrix.txt"))
        val regenerated = fixture(root.resolve("regenerated-detector-refusal.txt"))
        var passed = 0
        ExpectedQrMatrixDecoder.validate(native.size, native.modules)
        check(ExpectedQrMatrixDecoder.requireUr(native.expected) == native.expected)
        passed++
        ExpectedQrMatrixDecoder.validate(regenerated.size, regenerated.modules)
        check(ExpectedQrMatrixDecoder.requireUr(regenerated.expected) == regenerated.expected)
        passed++
        for (size in listOf(0, 20, 178, Int.MAX_VALUE)) {
            rejected("matrix size") { ExpectedQrMatrixDecoder.validate(size, "") }
            passed++
        }
        rejected("module length") {
            ExpectedQrMatrixDecoder.validate(native.size, native.modules.dropLast(1))
        }
        passed++
        rejected("nonbinary module") {
            ExpectedQrMatrixDecoder.validate(native.size, "x" + native.modules.drop(1))
        }
        passed++
        rejected("blank matrix") { ExpectedQrMatrixDecoder.validate(21, "0".repeat(21 * 21)) }
        passed++
        rejected("corrupt module") {
            ExpectedQrMatrixDecoder.validate(native.size, native.modules.replaceRange(0, 1, "x"))
        }
        passed++
        rejected("non-UR QR") { ExpectedQrMatrixDecoder.requireUr("https://example.invalid") }
        passed++
        println("Expected native QR matrix controls: $passed passed")
    }
}
