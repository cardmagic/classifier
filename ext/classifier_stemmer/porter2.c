/* Porter2, the Snowball English stemmer, written for classifier from the
   published description of the algorithm:

     https://snowballstem.org/algorithms/english/stemmer.html

   Classifier checks it word for word against the Snowball project's own
   libstemmer (release 2.2.0, english) on a large word list; see
   test/stemmer. No Snowball code is copied here.

   The word is handled as bytes, as Snowball's UTF-8 stemmer does: only
   ASCII letters are letters of the algorithm, and a character of more
   than one byte counts as one non-vowel. Steps that count characters
   ("at least three letters", "two letters before -ies") count UTF-8
   characters, so a valid UTF-8 word stems as libstemmer stems it.
   Input that is not valid UTF-8 still stems safely; each byte that does
   not continue a character then counts as one. Like libstemmer, this
   does not change upper case, and an upper-case letter is a non-vowel.

   Every function stays inside 0 ... len of the word, and the result is
   never longer than the word.
*/

#include <string.h>

#include "stemmer.h"

typedef struct {
    unsigned char *b; /* the word */
    int len;          /* its current length in bytes */
    int p1, p2;       /* the starts of the regions R1 and R2 */
    int y_found;      /* the prelude changed a 'y' to 'Y' */
} porter2;

/* A suffix rule: a suffix and what replaces it. */
typedef struct {
    const char *suffix;
    const char *replacement; /* NULL: the step does something else */
} rule;

/* ---- letters ---------------------------------------------------------- */

static int is_v(int c)
{
    return c == 'a' || c == 'e' || c == 'i' || c == 'o' || c == 'u' || c == 'y';
}

/* v_WXY: a vowel, w, x or Y */
static int is_v_wxy(int c)
{
    return is_v(c) || c == 'w' || c == 'x' || c == 'Y';
}

static int is_valid_li(int c)
{
    return c != 0 && strchr("cdeghkmnrt", c) != NULL;
}

static int is_continuation(int c)
{
    return (c & 0xC0) == 0x80;
}

/* The start of the character that ends just before byte i (i > 0). */
static int char_before(const porter2 *z, int i)
{
    i--;
    while (i > 0 && is_continuation(z->b[i])) i--;
    return i;
}

/* The byte after the character that starts at byte i (i < len). */
static int char_after(const porter2 *z, int i)
{
    i++;
    if (z->b[i - 1] >= 0xC0) {
        while (i < z->len && is_continuation(z->b[i])) i++;
    }
    return i;
}

/* TRUE when b[0 ... end) holds at least n characters. */
static int has_chars(const porter2 *z, int end, int n)
{
    int i = 0;
    while (n > 0) {
        if (i >= end) return 0;
        i = char_after(z, i);
        n--;
    }
    return 1;
}

/* Is the character that starts at byte i a vowel? Only an ASCII byte can
   be one. */
static int vowel_at(const porter2 *z, int i)
{
    return is_v(z->b[i]);
}

/* TRUE when b[0 ... end) contains a vowel. */
static int vowel_before(const porter2 *z, int end)
{
    int i;
    for (i = 0; i < end; i++) {
        if (is_v(z->b[i])) return 1;
    }
    return 0;
}

/* ---- suffixes --------------------------------------------------------- */

static int ends_with(const porter2 *z, const char *s)
{
    int n = (int)strlen(s);
    return n <= z->len && memcmp(z->b + z->len - n, s, n) == 0;
}

/* The longest suffix of the word among rules[0 ... count), or -1.
   Snowball's among takes the longest match, and a step whose match fails
   a condition does not go on to a shorter one. */
static int longest(const porter2 *z, const rule *rules, int count)
{
    int best = -1, best_len = -1, i;
    for (i = 0; i < count; i++) {
        int n = (int)strlen(rules[i].suffix);
        if (n > best_len && ends_with(z, rules[i].suffix)) {
            best = i;
            best_len = n;
        }
    }
    return best;
}

/* Replaces the bytes from start to the end of the word with s, which is
   never longer than what it replaces. */
static void replace_end(porter2 *z, int start, const char *s)
{
    int n = (int)strlen(s);
    memcpy(z->b + start, s, n);
    z->len = start + n;
}

/* Adds one letter at the end of the word. Callers only do this after
   removing at least two letters, so it stays inside the buffer. */
static void append(porter2 *z, int c)
{
    z->b[z->len++] = (unsigned char)c;
}

/* ---- the algorithm ---------------------------------------------------- */

/* shortv: the word up to byte end ends in a short syllable. That is a
   non-vowel other than w, x or Y after a vowel after a non-vowel, or,
   at the start of the word, a non-vowel after a vowel. */
static int short_syllable(const porter2 *z, int end)
{
    int c1, c2;
    if (end <= 0) return 0;
    c1 = char_before(z, end);
    if (vowel_at(z, c1) || c1 <= 0) return 0;
    c2 = char_before(z, c1);
    if (!vowel_at(z, c2)) return 0;
    if (c2 == 0) return 1;
    /* c1 is a non-vowel; for the first form it must not be w, x or Y,
       and the character before the vowel must be a non-vowel */
    return !is_v_wxy(z->b[c1]) && !vowel_at(z, char_before(z, c2));
}

static const char *const exception1_words[][2] = {
    {"skis", "ski"},   {"skies", "sky"}, {"dying", "die"},
    {"lying", "lie"},  {"tying", "tie"}, {"idly", "idl"},
    {"gently", "gentl"}, {"ugly", "ugli"}, {"early", "earli"},
    {"only", "onli"},  {"singly", "singl"},
    /* invariant forms */
    {"sky", "sky"},    {"news", "news"}, {"howe", "howe"},
    {"atlas", "atlas"}, {"cosmos", "cosmos"}, {"bias", "bias"},
    {"andes", "andes"},
};

static int exception1(porter2 *z)
{
    size_t i;
    for (i = 0; i < sizeof(exception1_words) / sizeof(exception1_words[0]); i++) {
        const char *word = exception1_words[i][0];
        if ((int)strlen(word) == z->len && memcmp(z->b, word, z->len) == 0) {
            replace_end(z, 0, exception1_words[i][1]);
            return 1;
        }
    }
    return 0;
}

static const char *const exception2_words[] = {
    "inning", "outing", "canning", "herring", "earring",
    "proceed", "exceed", "succeed",
};

static int exception2(const porter2 *z)
{
    size_t i;
    for (i = 0; i < sizeof(exception2_words) / sizeof(exception2_words[0]); i++) {
        const char *word = exception2_words[i];
        if ((int)strlen(word) == z->len && memcmp(z->b, word, z->len) == 0) return 1;
    }
    return 0;
}

/* Removes an initial apostrophe, and marks an initial y, and a y after a
   vowel, as the consonant Y. */
static void prelude(porter2 *z)
{
    int i;
    if (z->len > 0 && z->b[0] == '\'') {
        memmove(z->b, z->b + 1, z->len - 1);
        z->len--;
    }
    if (z->len > 0 && z->b[0] == 'y') {
        z->b[0] = 'Y';
        z->y_found = 1;
    }
    /* Left to right, so in "ayyy" the second y follows a Y, which is not a
       vowel, and the third follows a y, which is. */
    for (i = 0; i + 1 < z->len; i++) {
        if (is_v(z->b[i]) && z->b[i + 1] == 'y') {
            z->b[i + 1] = 'Y';
            z->y_found = 1;
        }
    }
}

/* Moves from byte i past the next vowel. Returns -1 when there is none. */
static int past_vowel(const porter2 *z, int i)
{
    while (i < z->len) {
        if (vowel_at(z, i)) return i + 1;
        i = char_after(z, i);
    }
    return -1;
}

/* Moves from byte i past the next non-vowel. Returns -1 when there is
   none. */
static int past_non_vowel(const porter2 *z, int i)
{
    while (i < z->len) {
        if (!vowel_at(z, i)) return char_after(z, i);
        i++;
    }
    return -1;
}

static void mark_regions(porter2 *z)
{
    static const char *const prefixes[] = {"gener", "commun", "arsen"};
    int i = -1;
    size_t p;
    z->p1 = z->len;
    z->p2 = z->len;
    for (p = 0; p < sizeof(prefixes) / sizeof(prefixes[0]); p++) {
        int n = (int)strlen(prefixes[p]);
        if (n <= z->len && memcmp(z->b, prefixes[p], n) == 0) {
            i = n;
            break;
        }
    }
    if (i < 0) {
        i = past_vowel(z, 0);
        if (i < 0) return;
        i = past_non_vowel(z, i);
        if (i < 0) return;
    }
    z->p1 = i;
    i = past_vowel(z, i);
    if (i < 0) return;
    i = past_non_vowel(z, i);
    if (i < 0) return;
    z->p2 = i;
}

static void step_1a(porter2 *z)
{
    static const rule apostrophes[] = {{"'", ""}, {"'s", ""}, {"'s'", ""}};
    static const rule rules[] = {
        {"sses", "ss"}, {"ied", NULL}, {"ies", NULL}, {"s", NULL},
        {"us", NULL},   {"ss", NULL},
    };
    int r = longest(z, apostrophes, 3);
    int start;
    if (r >= 0) z->len -= (int)strlen(apostrophes[r].suffix);

    r = longest(z, rules, 6);
    if (r < 0) return;
    start = z->len - (int)strlen(rules[r].suffix);
    switch (r) {
    case 0:
        replace_end(z, start, "ss");
        break;
    case 1: case 2:
        /* -i after two or more letters, otherwise -ie: ties -> tie,
           cries -> cri */
        replace_end(z, start, has_chars(z, start, 2) ? "i" : "ie");
        break;
    case 3:
        /* delete the s when a vowel comes before the letter before it:
           gas -> gas, gaps -> gap */
        if (start > 0 && vowel_before(z, char_before(z, start))) z->len = start;
        break;
    default:
        break; /* -us and -ss stay */
    }
}

static void step_1b(porter2 *z)
{
    static const rule rules[] = {
        {"eed", "ee"}, {"eedly", "ee"}, {"ed", NULL},
        {"edly", NULL}, {"ing", NULL},  {"ingly", NULL},
    };
    static const char *const doubles[] = {"bb", "dd", "ff", "gg", "mm", "nn", "pp", "rr", "tt"};
    int r = longest(z, rules, 6);
    int start;
    size_t d;
    if (r < 0) return;
    start = z->len - (int)strlen(rules[r].suffix);
    if (rules[r].replacement && start >= z->p1) replace_end(z, start, rules[r].replacement);
    if (rules[r].replacement || !vowel_before(z, start)) return;
    z->len = start;

    if (ends_with(z, "at") || ends_with(z, "bl") || ends_with(z, "iz")) {
        append(z, 'e');
        return;
    }
    for (d = 0; d < sizeof(doubles) / sizeof(doubles[0]); d++) {
        if (ends_with(z, doubles[d])) {
            z->len--;
            return;
        }
    }
    if (z->len == z->p1 && short_syllable(z, z->len)) append(z, 'e');
}

/* A final y or Y after a non-vowel that is not the first letter becomes
   i: cry -> cri, by -> by, say -> say. */
static void step_1c(porter2 *z)
{
    int c;
    if (z->len < 2) return;
    if (z->b[z->len - 1] != 'y' && z->b[z->len - 1] != 'Y') return;
    c = char_before(z, z->len - 1);
    if (vowel_at(z, c) || c == 0) return;
    z->b[z->len - 1] = 'i';
}

static void step_2(porter2 *z)
{
    static const rule rules[] = {
        {"tional", "tion"}, {"enci", "ence"},  {"anci", "ance"},
        {"abli", "able"},   {"entli", "ent"},  {"izer", "ize"},
        {"ization", "ize"}, {"ational", "ate"}, {"ation", "ate"},
        {"ator", "ate"},    {"alism", "al"},   {"aliti", "al"},
        {"alli", "al"},     {"fulness", "ful"}, {"ousli", "ous"},
        {"ousness", "ous"}, {"iveness", "ive"}, {"iviti", "ive"},
        {"biliti", "ble"},  {"bli", "ble"},    {"ogi", NULL},
        {"fulli", "ful"},   {"lessli", "less"}, {"li", NULL},
    };
    int r = longest(z, rules, (int)(sizeof(rules) / sizeof(rules[0])));
    int start;
    if (r < 0) return;
    start = z->len - (int)strlen(rules[r].suffix);
    if (start < z->p1) return;
    if (rules[r].replacement) {
        replace_end(z, start, rules[r].replacement);
    } else if (strcmp(rules[r].suffix, "ogi") == 0 && start > 0 && z->b[start - 1] == 'l') {
        replace_end(z, start, "og");
    } else if (strcmp(rules[r].suffix, "li") == 0 && start > 0 && is_valid_li(z->b[start - 1])) {
        z->len = start;
    }
}

static void step_3(porter2 *z)
{
    static const rule rules[] = {
        {"tional", "tion"}, {"ational", "ate"}, {"alize", "al"},
        {"icate", "ic"},    {"iciti", "ic"},    {"ical", "ic"},
        {"ful", ""},        {"ness", ""},       {"ative", NULL},
    };
    int r = longest(z, rules, (int)(sizeof(rules) / sizeof(rules[0])));
    int start;
    if (r < 0) return;
    start = z->len - (int)strlen(rules[r].suffix);
    if (start < z->p1) return;
    if (rules[r].replacement) {
        replace_end(z, start, rules[r].replacement);
    } else if (start >= z->p2) { /* ative: delete in R2 */
        z->len = start;
    }
}

static void step_4(porter2 *z)
{
    static const rule rules[] = {
        {"al", ""},   {"ance", ""}, {"ence", ""}, {"er", ""},  {"ic", ""},
        {"able", ""}, {"ible", ""}, {"ant", ""},  {"ement", ""},
        {"ment", ""}, {"ent", ""},  {"ism", ""},  {"ate", ""}, {"iti", ""},
        {"ous", ""},  {"ive", ""},  {"ize", ""},  {"ion", NULL},
    };
    int r = longest(z, rules, (int)(sizeof(rules) / sizeof(rules[0])));
    int start;
    if (r < 0) return;
    start = z->len - (int)strlen(rules[r].suffix);
    if (start < z->p2) return;
    if (rules[r].replacement) {
        z->len = start;
    } else if (start > 0 && (z->b[start - 1] == 's' || z->b[start - 1] == 't')) {
        z->len = start; /* ion after s or t */
    }
}

static void step_5(porter2 *z)
{
    int start;
    if (z->len < 1) return;
    start = z->len - 1;
    if (z->b[start] == 'e' && (start >= z->p2 || (start >= z->p1 && !short_syllable(z, start)))) {
        z->len = start;
    } else if (z->b[start] == 'l' && start >= z->p2 && start > 0 && z->b[start - 1] == 'l') {
        z->len = start;
    }
}

static void postlude(porter2 *z)
{
    int i;
    if (!z->y_found) return;
    for (i = 0; i < z->len; i++) {
        if (z->b[i] == 'Y') z->b[i] = 'y';
    }
}

int classifier_porter2_stem(char *b, int len)
{
    porter2 z;
    z.b = (unsigned char *)b;
    z.len = len;
    z.p1 = z.p2 = len;
    z.y_found = 0;

    if (exception1(&z)) return z.len;
    if (!has_chars(&z, z.len, 3)) return z.len;

    prelude(&z);
    mark_regions(&z);
    step_1a(&z);
    if (!exception2(&z)) {
        step_1b(&z);
        step_1c(&z);
        step_2(&z);
        step_3(&z);
        step_4(&z);
        step_5(&z);
    }
    postlude(&z);
    return z.len;
}
