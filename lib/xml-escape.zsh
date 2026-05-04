# lib/xml-escape.zsh — sourced by both install.sh and the plist-escape test.
# Defining this in one place keeps the production code path and the test
# exercising the SAME logic; otherwise drift between two copies hides bugs.
#
# Pure zsh string substitution, no fork/exec. Order matters: escape & first
# so we don't double-escape the & in &lt;/&gt;.
xml_escape() {
  local s="$1"
  s="${s//&/&amp;}"
  s="${s//</&lt;}"
  s="${s//>/&gt;}"
  s="${s//\"/&quot;}"
  s="${s//\'/&apos;}"
  printf '%s' "$s"
}
