import XCTest
@testable import CNCCore

final class WriteSourceTests: XCTestCase {
    // MARK: What was typed into the link field

    func testAWebAddressIsALink() {
        XCTAssertEqual(
            WriteLink.read("https://example.com/articles/pens?id=3"),
            .web(URL(string: "https://example.com/articles/pens?id=3")!)
        )
    }

    func testAnAddressWithoutASchemeIsReadAsHTTPS() {
        XCTAssertEqual(WriteLink.read("  example.com/notes  "), .web(URL(string: "https://example.com/notes")!))
    }

    func testAPlainHTTPAddressIsUpgraded() {
        XCTAssertEqual(WriteLink.read("http://example.com/a"), .web(URL(string: "https://example.com/a")!))
    }

    func testYouTubeLinksAreRecognisedInEveryCommonShape() {
        for link in [
            "https://www.youtube.com/watch?v=jNQXAC9IVRw",
            "https://youtu.be/jNQXAC9IVRw?t=4",
            "https://m.youtube.com/watch?v=jNQXAC9IVRw&list=x",
            "youtube.com/shorts/jNQXAC9IVRw",
            "https://www.youtube.com/live/jNQXAC9IVRw",
            "https://www.youtube.com/embed/jNQXAC9IVRw",
        ] {
            XCTAssertEqual(WriteLink.read(link), .video, link)
        }
    }

    func testWordsThatAreNotAnAddressAreNotALink() {
        for text in ["", "   ", "hello there", "notes.", "file:///etc/hosts", "ftp://example.com/a", "javascript:alert(1)"] {
            XCTAssertEqual(WriteLink.read(text), .none, text)
        }
    }

    func testAnAddressOnThisDeviceOrNetworkIsRefused() {
        for text in ["https://localhost/a", "http://127.0.0.1:8080/", "https://192.168.4.1/", "https://10.0.0.5/x", "https://[::1]/"] {
            XCTAssertEqual(WriteLink.read(text), .none, text)
        }
    }

    // MARK: A web page

    func testAnArticleIsReadWithoutMenusScriptsOrStyles() {
        let html = """
        <html><head><title>Choosing a pen &amp; paper</title><style>p{color:red}</style></head>
        <body><nav><a href="/">Home</a><a href="/shop">Shop</a></nav>
        <article><h1>Choosing a pen</h1>
        <p>A fineliner gives an even line.</p>
        <script>track("view")</script>
        <p>A ballpoint needs <em>pressure</em>&nbsp;to write &mdash; and speed.</p>
        <ul><li>Fineliner</li><li>Ballpoint</li></ul>
        </article><footer>Copyright 2026</footer></body></html>
        """
        let page = ReadableText.page(html: html)
        XCTAssertEqual(page.title, "Choosing a pen & paper")
        XCTAssertEqual(
            page.text,
            "Choosing a pen\nA fineliner gives an even line.\nA ballpoint needs pressure to write — and speed.\n- Fineliner\n- Ballpoint"
        )
    }

    func testAPageWithoutAnArticleUsesItsBody() {
        let html = "<body><header>Site</header><div><p>First.</p><p>Second &#8211; done&#x21;</p></div><aside>Ads</aside></body>"
        XCTAssertEqual(ReadableText.page(html: html).text, "First.\nSecond – done!")
    }

    func testTheLongestArticleWinsWhenAPageHasSeveral() {
        let html = """
        <article><p>Teaser.</p></article>
        <article><p>The whole story, told at length across the page.</p></article>
        """
        XCTAssertEqual(ReadableText.page(html: html).text, "The whole story, told at length across the page.")
    }

    func testCommentsAndHiddenMarkupLeaveNothingBehind() {
        let html = "<body><!-- <p>draft</p> --><p>Shown.</p><noscript><p>Turn on scripts</p></noscript><svg><text>x</text></svg></body>"
        XCTAssertEqual(ReadableText.page(html: html).text, "Shown.")
    }

    func testAnAngleBracketInsideAnAttributeDoesNotEndTheTag() {
        let html = """
        <body><p data-note="a > b" title='x>y'>Shown.</p><div data-mw='{"wt":"&lt;ref name=\\"R1\\">{{cite}}"}'>Also shown.</div></body>
        """
        XCTAssertEqual(ReadableText.page(html: html).text, "Shown.\nAlso shown.")
    }

    func testATagWithAStrayQuoteIsStillTakenOut() {
        XCTAssertEqual(ReadableText.page(html: "<body><p title=it's>Shown.</p><p>More.</p></body>").text, "Shown.\nMore.")
    }

    func testFootnoteAndEditMarkersAreTakenOut() {
        let html = "<body><h2>History<span>[<a>edit</a>]</span></h2><p>Pens came first.<sup><a>[12]</a></sup> Then ink.<sup>[citation needed]</sup> A list [a, b] stays.</p></body>"
        XCTAssertEqual(ReadableText.page(html: html).text, "History\nPens came first. Then ink. A list [a, b] stays.")
    }

    func testAPageWithNoWordsGivesNoText() {
        XCTAssertEqual(ReadableText.page(html: "<html><body><script>app()</script></body></html>").text, "")
    }

    func testTextThatIsNotMarkupComesBackAsItIs() {
        XCTAssertEqual(ReadableText.page(html: "Just two\n\n\nlines.").text, "Just two\nlines.")
    }

    // MARK: A PDF's text

    func testLinesOfOneParagraphAreJoined() {
        let page = """
        The lift lowers the pen by a fixed distance and does
        not feel the paper, so the pen has to be seated at
        the right height before a plot.
        The next paragraph starts here and also runs on over
        more than one line.
        """
        XCTAssertEqual(
            ReadableText.pdf(pages: [page]),
            "The lift lowers the pen by a fixed distance and does not feel the paper, so the pen has to be seated at the right height before a plot.\n"
                + "The next paragraph starts here and also runs on over more than one line."
        )
    }

    func testAWordSplitAtALineEndIsPutBackTogether() {
        let page = """
        Seating the pen at its drawing height keeps the pres-
        sure even from one end of the sheet to the other end.
        """
        XCTAssertEqual(
            ReadableText.pdf(pages: [page]),
            "Seating the pen at its drawing height keeps the pressure even from one end of the sheet to the other end."
        )
    }

    func testBlankLinesAndPagesSeparateParagraphs() {
        XCTAssertEqual(ReadableText.pdf(pages: ["One.\n\nTwo.", "  ", "Three."]), "One.\nTwo.\nThree.")
    }

    func testAPDFWithNoTextGivesNoText() {
        XCTAssertEqual(ReadableText.pdf(pages: ["", " \n "]), "")
    }

    // MARK: What the pen can draw

    private let hand = StrokeFontLibrary.resolve("EMS Casual Hand")
    /// Plain capitals, small letters, digits and typewriter punctuation only.
    private let plainFont = StrokeFontLibrary.sans

    func testMarksALetteringLacksBecomeOnesItHas() {
        let made = WriteText.plottable("“Seat” the pen’s tip — then… go\u{00A0}on\t• first", font: plainFont)
        XCTAssertEqual(made.text, "\"Seat\" the pen's tip - then... go on - first")
        XCTAssertEqual(made.dropped, [])
    }

    func testAnAccentedLetterFallsBackToThePlainLetter() {
        XCTAssertEqual(WriteText.plottable("café naïve", font: plainFont).text, "cafe naive")
    }

    func testALetteringKeepsEveryMarkItHas() {
        XCTAssertTrue(hand.hasGlyph(for: "é"), "the handwriting letterings are meant to include accents")
        XCTAssertEqual(WriteText.plottable("café", font: hand).text, "café")
    }

    func testCharactersWithNoShapeAreDroppedAndListedOnce() {
        let made = WriteText.plottable("Pens 笔 and 笔 ink ✒", font: hand)
        XCTAssertEqual(made.text, "Pens and ink")
        XCTAssertEqual(made.dropped, ["笔", "✒"])
    }

    func testAReplysMarkdownIsTakenOut() {
        XCTAssertEqual(
            WriteText.plain(reply: "# Heading\n**Bold** and `code` and *slanted*\n* item\n1. kept\n> quoted"),
            "Heading\nBold and code and slanted\n- item\n1. kept\nquoted"
        )
    }

    func testBlankLinesCollapseToOneParagraphBreak() {
        XCTAssertEqual(WriteText.plottable("One.\r\n\r\n\n  Two.  \n", font: hand).text, "One.\nTwo.")
    }
}
