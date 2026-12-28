#!/bin/sh
# tests/term-resize.sh - the keyboard opens and closes over the terminal: the prompt stays in sight, no row is lost.
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
command -v "${CC:-cc}" >/dev/null 2>&1 || { echo "term-resize: skipped (no cc)"; exit 0; }
[ "$(uname)" = Linux ] || { echo "term-resize: skipped (not Linux)"; exit 0; }
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/t.c" <<E2
#define main real_main
#include "$ROOT/backend/ioniqtermd.c"
#undef main
static Term t;
static int bad;
static void feed(const char *s) { term_feed(&t, (const unsigned char *)s, strlen(s)); }
static void row(int r, const char *want, const char *what) {
	char b[MAX_COLS + 1]; int n = t.cols;
	for (int c = 0; c < n; c++) b[c] = (char)t.main_buf[r][c].ch;
	while (n && b[n - 1] == ' ') n--;
	b[n] = 0;
	int ok = !strcmp(b, want); bad |= !ok;
	printf("%s: %s (row %d: '%s')\n", ok ? "ok" : "FAIL", what, r, b);
}
int main(void) {
	char b[32];
	term_init(&t, 122, 21);
	for (int i = 1; i <= 17; i++) { snprintf(b, sizeof b, "file%02d\r\n", i); feed(b); }
	feed("# ");
	term_resize(&t, 122, 9); feed("id");
	row(8, "# id", "keyboard opens: the prompt is the last row"); row(7, "file17", "with the newest output above");
	term_resize(&t, 122, 21);
	row(0, "file01", "keyboard closes: the first rows are back"); row(17, "# id", "and the prompt"); row(18, "", "nothing below it");
	term_resize(&t, 122, 9); feed("\r\nout\r\n# "); term_resize(&t, 122, 21);
	row(8, "#", "output meanwhile: the rows stay as they were"); row(7, "out", "in order"); row(9, "", "empty below");
	feed("\033[H\033[2J# "); term_resize(&t, 122, 9); term_resize(&t, 122, 21);
	row(0, "#", "a cleared screen stays cleared"); row(1, "", "without old rows");
	term_init(&t, 122, 21);
	for (int i = 1; i <= 17; i++) { snprintf(b, sizeof b, "file%02d\r\n", i); feed(b); }
	feed("\033[?1049hvi"); term_resize(&t, 122, 9); feed("\033[?1049l# ");
	row(8, "#", "an editor closes with the keyboard open: the prompt is there"); row(7, "file17", "below the output");
	return bad;
}
E2
"${CC:-cc}" -w -g ${SAN--fsanitize=address,undefined} -o "$TMP/t" "$TMP/t.c" -lpthread 2>/dev/null || "${CC:-cc}" -w -o "$TMP/t" "$TMP/t.c" -lpthread
"$TMP/t" > "$TMP/out" || { cat "$TMP/out"; echo "term-resize: FAILED"; exit 1; }
echo "term-resize: ok"
