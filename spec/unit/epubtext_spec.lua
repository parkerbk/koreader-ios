describe("EPUB text", function()
    local EpubText
    setup(function()
        EpubText = require("epubtext")
    end)

    it("finds the package file", function()
        assert.are.equal("OEBPS/content.opf", EpubText.getPackagePath(
            [[<container><rootfiles><rootfile media-type="x" full-path="OEBPS/content.opf"/></rootfiles></container>]]))
        assert.is_nil(EpubText.getPackagePath("<container/>"))
    end)
    it("follows the spine", function()
        local package = [[<package><manifest>
            <item id="b" href="text/b%20two.xhtml" media-type="application/xhtml+xml"/>
            <item href='../a.html' id='a' media-type='text/html'/>
            <item id="n" href="notes.xhtml" media-type="application/xhtml+xml"/>
            <item id="css" href="s.css" media-type="text/css"/></manifest>
            <spine><itemref idref="a"/><itemref idref="css"/><itemref idref="n" linear="no"/><itemref idref="b"/></spine></package>]]
        assert.are.same({ "a.html", "OEBPS/text/b two.xhtml" }, EpubText.getChapterPaths(package, "OEBPS/content.opf"))
    end)
    it("keeps paragraphs and drops the rest", function()
        assert.are.equal("Chapter 1\nIt was late,\nand dark.\nShe left.", EpubText.toText(
            "<html><head><title>x</title></head><body class='y'><style>p { }</style><h1>Chapter 1</h1>\n<p>It was\n late,<br/>and <i>dark</i>.</p><p> </p><p>She left.</p></body></html>"))
    end)
end)
