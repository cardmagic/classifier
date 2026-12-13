#ifndef CLASSIFIER_STEMMER_H
#define CLASSIFIER_STEMMER_H

/* Stems b[0..k] in place with Martin Porter's algorithm (porter.c) and
   returns the new last index. k is the index of the last byte. */
int classifier_porter_stem(char *b, int k);

/* Stems the len bytes at b in place with Porter2, the Snowball English
   stemmer (porter2.c), and returns the new length. The result is never
   longer than the word. */
int classifier_porter2_stem(char *b, int len);

#endif
