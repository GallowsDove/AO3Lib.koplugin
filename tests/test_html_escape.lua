local escape = require("ao3lib.core.html").escape
assert(escape([[&<>"']]) == "&amp;&lt;&gt;&quot;&#39;")
assert(escape("&lt;") == "&amp;lt;")
assert(escape(nil) == "" and escape(false) == "" and escape(0) == "0")
assert(escape("Café") == "Café")
