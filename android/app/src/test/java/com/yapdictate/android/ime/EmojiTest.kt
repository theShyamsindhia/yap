package com.yapdictate.android.ime

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class EmojiTest {
    private companion object {
        val lines = File("src/main/assets/emoji/emoji.txt").readLines()
        val catalog = EmojiCatalog(lines) { true }
    }

    @After fun tidy() = EmojiHistory.resetForTest()

    private fun top(query: String, n: Int = 3) = catalog.search(query, limit = n).map { it.text }

    @Test
    fun holdsEveryEmojiOnce() {
        assertTrue("${catalog.size}", catalog.size > 1_880)
        assertEquals(EmojiGroup.entries.toSet() - EmojiGroup.Recent, catalog.groups.keys)
        val all = catalog.groups.values.flatten().map { it.text }
        assertEquals(all.size, all.toSet().size)
        assertTrue("the keycap starts with the mark groups do", "#️⃣" in all)
    }

    @Test
    fun findsWhatPeopleMean() {
        val wanted = mapOf(
            "pizza" to "🍕", "lol" to "😂", "thumbs up" to "👍", "heart eyes" to "😍", "fire" to "🔥", "party" to "🎉",
            "crying laughing" to "😂", "coffee" to "☕", "india" to "🇮🇳", "THUMBS-UP" to "👍", "phoenix" to "🐦‍🔥", "dog" to "🐶",
        )
        val misses = wanted.filter { (query, emoji) -> emoji !in top(query, 5) }.map { (q, e) -> "$q: ${top(q, 5)}, not $e" }
        assertTrue("$misses", misses.isEmpty())
        assertEquals("🍕", top("piz").first())
        assertTrue(top("zzqx").isEmpty() && top("").isEmpty() && top("  ").isEmpty())
    }

    @Test
    fun yoursComeFirstAmongEquals() {
        val plain = catalog.search("cat").map { it.text }
        val last = plain.last { it in catalog.search("cat").take(4).map { e -> e.text } }
        assertEquals(last, catalog.search("cat", recent = listOf(last)).first { e -> e.text == last }.text)
        val hearts = catalog.search("heart", limit = 40).map { it.text }
        val black = "🖤"
        assertTrue(catalog.search("heart", listOf(black), 40).map { it.text }.indexOf(black) <= hearts.indexOf(black))
    }

    @Test
    fun skinTonesReachEveryoneInThePicture() {
        assertEquals("👍🏽", catalog.find("👍")!!.inTone(3))
        assertEquals("👍", catalog.find("👍")!!.inTone(0))
        assertEquals("👩🏿‍❤️‍💋‍👨🏿", catalog.find("👩‍❤️‍💋‍👨")!!.inTone(5))
        assertEquals("a pizza has no tone", "🍕", catalog.find("🍕")!!.inTone(5))
        assertEquals("👍", catalog.find("👍🏿")!!.text)
        assertNull(catalog.find("x"))
    }

    @Test
    fun leavesOutWhatThePhoneCannotDraw() {
        val older = EmojiCatalog(lines) { it != "🐦‍🔥" && it != "👯🏻" }
        assertNull(older.find("🐦‍🔥"))
        assertFalse("no tones it can't draw, either", older.find("👯")!!.hasTones)
    }

    @Test
    fun remembersTheLatestFirst() {
        EmojiHistory.used("🍕")
        EmojiHistory.used("🔥")
        EmojiHistory.used("🍕")
        assertEquals(listOf("🍕", "🔥"), EmojiHistory.recent)
        val shelf = EmojiHistory.shelf(10)
        assertEquals(listOf("🍕", "🔥"), shelf.take(2))
        assertEquals(10, shelf.size)
        assertEquals(shelf.size, shelf.toSet().size)
        repeat(100) { EmojiHistory.used("$it") }
        assertEquals(48, EmojiHistory.recent.size)
    }

    @Test
    fun deletesPlainCharactersOneAtATime() {
        assertEquals(1, DeleteScrubber.lastCharacter("hello"))
        assertEquals(1, DeleteScrubber.lastCharacter("👍 "))
        assertEquals(2, DeleteScrubber.lastCharacter("ok👍"))
    }
}
