/*
 * Ruby bindings for the stemmers in porter.c and porter2.c.
 *
 * Classifier::Stemmer.porter(word) returns what fast-stemmer 1.0.2's
 * Stemmer.stem_word returned: the word's bytes up to the first NUL,
 * stemmed, as a new binary (ASCII-8BIT) String. Classifier::Stemmer.porter2
 * does the same with Porter2.
 *
 * Like fast-stemmer, this extension is not marked Ractor-safe, so these
 * methods run only on the main Ractor.
 */

#include <ruby.h>
#include <limits.h>
#include <string.h>

#include "stemmer.h"

typedef enum { PORTER, PORTER2 } algorithm;

static VALUE stem(VALUE word, algorithm algo)
{
    const char *src;
    const char *nul;
    long len;
    VALUE result;
    char *b;

    StringValue(word);
    src = RSTRING_PTR(word);
    len = RSTRING_LEN(word);
    /* fast-stemmer copied the word with strncpy and measured it with
       strlen, so a NUL ended the word. */
    nul = memchr(src, '\0', (size_t)len);
    if (nul) len = (long)(nul - src);

    /* The result is a fresh binary String holding a copy of the word,
       stemmed in place. A stem is never longer than its word. */
    result = rb_str_new(src, len);
    RB_GC_GUARD(word);

    /* The stemmers index with int; a word too long for that is returned
       as it is. */
    if (len >= INT_MAX) return result;

    b = RSTRING_PTR(result);
    if (algo == PORTER) {
        /* fast-stemmer passed strlen - 1, which is -1 for "" and returns
           it unchanged. */
        if (len > 0) len = classifier_porter_stem(b, (int)len - 1) + 1;
    } else {
        len = classifier_porter2_stem(b, (int)len);
    }
    rb_str_set_len(result, len);
    return result;
}

/*
 * call-seq:
 *   Classifier::Stemmer.porter(word) -> String
 *
 * Stems +word+ with Martin Porter's algorithm.
 */
static VALUE rb_porter(VALUE self, VALUE word)
{
    return stem(word, PORTER);
}

/*
 * call-seq:
 *   Classifier::Stemmer.porter2(word) -> String
 *
 * Stems +word+ with Porter2, the Snowball English stemmer.
 */
static VALUE rb_porter2(VALUE self, VALUE word)
{
    return stem(word, PORTER2);
}

void Init_stemmer_ext(void)
{
    VALUE mClassifier = rb_define_module("Classifier");
    VALUE mStemmer = rb_define_module_under(mClassifier, "Stemmer");
    VALUE mNative = rb_define_module_under(mStemmer, "Native");

    rb_define_module_function(mNative, "porter", rb_porter, 1);
    rb_define_module_function(mNative, "porter2", rb_porter2, 1);
}
