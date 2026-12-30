/*
 * Sparse Gram matrix and symmetric eigendecomposition for LSI.
 *
 * sparse_gram builds the document-by-document matrix A^T A directly from
 * sparse document vectors, so no dense term-by-document matrix is needed.
 * symmetric_eigen uses Householder tridiagonalization followed by the
 * implicit QL algorithm (EISPACK tred2/tql2).
 */

#include "linalg.h"
#include <float.h>

#define EIGEN_MAX_ITERATIONS 64
/* Largest term index sparse_gram accepts; work arrays are sized by it. */
#define MAX_TERM_INDEX ((1L << 24) - 1)

/*
 * Validates one sparse entry and returns its term index. The sizing pass and
 * the copy pass share it, so an input array that changes between the two
 * passes cannot slip a different value past the second check.
 */
static long validate_sparse_entry(VALUE term, VALUE value)
{
    if (!RB_INTEGER_TYPE_P(term)) rb_raise(rb_eTypeError, "term indices must be Integers");
    if (!FIXNUM_P(term)) {
        /* Every Bignum is outside the accepted range: negative Bignums are
           below zero and positive Bignums are above MAX_TERM_INDEX, since
           Bignum magnitudes start at 2**62. Classify by sign without
           converting, so a Bignum index raises the documented ArgumentError
           instead of a TypeError. */
        if (NUM2DBL(term) < 0) rb_raise(rb_eArgError, "term indices must not be negative");
        rb_raise(rb_eArgError, "term index is larger than the maximum of %ld",
                 (long)MAX_TERM_INDEX);
    }
    long index = FIX2LONG(term);
    if (index < 0) rb_raise(rb_eArgError, "term indices must not be negative");
    if (index > MAX_TERM_INDEX) {
        rb_raise(rb_eArgError, "term index %ld is larger than the maximum of %ld",
                 index, (long)MAX_TERM_INDEX);
    }
    if (!RB_INTEGER_TYPE_P(value) && !RB_FLOAT_TYPE_P(value)) {
        rb_raise(rb_eTypeError, "term values must be Numeric");
    }
    return index;
}

/*
 * Checks every document before anything is allocated, so a bad argument
 * raises without leaking. Returns the total number of nonzero entries and
 * sets *term_count to one past the largest term index.
 */
static long validate_sparse_columns(VALUE rb_indices, VALUE rb_values, long count, long *term_count)
{
    long total = 0;
    *term_count = 0;
    for (long j = 0; j < count; j++) {
        VALUE indices = rb_ary_entry(rb_indices, j);
        VALUE values = rb_ary_entry(rb_values, j);
        Check_Type(indices, T_ARRAY);
        Check_Type(values, T_ARRAY);
        long length = RARRAY_LEN(indices);
        if (RARRAY_LEN(values) != length) {
            rb_raise(rb_eArgError, "indices and values must have the same length");
        }
        for (long a = 0; a < length; a++) {
            long term = validate_sparse_entry(rb_ary_entry(indices, a), rb_ary_entry(values, a));
            if (term + 1 > *term_count) *term_count = term + 1;
        }
        total += length;
    }
    return total;
}

/*
 * Matrix.sparse_gram(indices, values) -> Matrix
 * indices[j] and values[j] hold the nonzero entries of document j.
 * The result is the symmetric matrix of document dot products.
 *
 * Work buffers come from ALLOCV, so Ruby frees them if an allocation
 * raises NoMemoryError partway through. The copy pass re-checks every
 * entry against the allocated limits, so an input array changed by
 * another thread between the sizing pass and the copy raises ArgumentError
 * instead of writing out of bounds.
 */
static VALUE rb_cmatrix_s_sparse_gram(VALUE klass, VALUE rb_indices, VALUE rb_values)
{
    Check_Type(rb_indices, T_ARRAY);
    Check_Type(rb_values, T_ARRAY);
    long count = RARRAY_LEN(rb_indices);
    if (RARRAY_LEN(rb_values) != count) {
        rb_raise(rb_eArgError, "indices and values must have the same length");
    }

    long term_count = 0;
    long total = validate_sparse_columns(rb_indices, rb_values, count, &term_count);

    VALUE starts_buf, terms_buf, weights_buf, offsets_buf, documents_buf, values_buf, fill_buf;
    long *starts = ALLOCV_N(long, starts_buf, (size_t)count + 1);
    long *terms = ALLOCV_N(long, terms_buf, (size_t)(total > 0 ? total : 1));
    double *weights = ALLOCV_N(double, weights_buf, (size_t)(total > 0 ? total : 1));
    long *offsets = ALLOCV_N(long, offsets_buf, (size_t)term_count + 1);
    long *posting_documents = ALLOCV_N(long, documents_buf, (size_t)(total > 0 ? total : 1));
    double *posting_values = ALLOCV_N(double, values_buf, (size_t)(total > 0 ? total : 1));
    long *fill = ALLOCV_N(long, fill_buf, (size_t)(term_count > 0 ? term_count : 1));

    memset(offsets, 0, sizeof(long) * ((size_t)term_count + 1));
    long position = 0;
    for (long j = 0; j < count; j++) {
        rb_thread_check_ints();
        VALUE indices = rb_ary_entry(rb_indices, j);
        VALUE values = rb_ary_entry(rb_values, j);
        Check_Type(indices, T_ARRAY);
        Check_Type(values, T_ARRAY);
        long length = RARRAY_LEN(indices);
        if (RARRAY_LEN(values) != length) {
            rb_raise(rb_eArgError, "indices and values must have the same length");
        }
        starts[j] = position;
        /*
         * rb_thread_check_ints above can let another Ruby thread change the
         * input arrays after validate_sparse_columns sized the buffers, so
         * re-validate every entry and check every write against the
         * allocated limits: a changed input raises instead of writing out
         * of bounds.
         */
        for (long a = 0; a < length; a++) {
            VALUE term_entry = rb_ary_entry(indices, a);
            VALUE weight_entry = rb_ary_entry(values, a);
            long term = validate_sparse_entry(term_entry, weight_entry);
            if (position >= total) {
                rb_raise(rb_eArgError, "sparse input grew while it was being copied");
            }
            if (term >= term_count) {
                rb_raise(rb_eArgError, "term index %ld is out of range for the validated input",
                         term);
            }
            terms[position] = term;
            weights[position] = NUM2DBL(weight_entry);
            offsets[term + 1]++;
            position++;
        }
    }
    starts[count] = position;
    for (long t = 0; t < term_count; t++) offsets[t + 1] += offsets[t];

    if (term_count > 0) memcpy(fill, offsets, sizeof(long) * (size_t)term_count);
    for (long j = 0; j < count; j++) {
        rb_thread_check_ints();
        for (long p = starts[j]; p < starts[j + 1]; p++) {
            long term = terms[p];
            posting_documents[fill[term]] = j;
            posting_values[fill[term]] = weights[p];
            fill[term]++;
        }
    }

    CMatrix *gram = cmatrix_alloc((size_t)count, (size_t)count);
    VALUE rb_gram = TypedData_Wrap_Struct(cClassifierMatrix, &cmatrix_type, gram);
    for (long i = 0; i < count; i++) {
        rb_thread_check_ints();
        double *row = gram->data + (size_t)i * (size_t)count;
        for (long q = starts[i]; q < starts[i + 1]; q++) {
            long term = terms[q];
            double weight = weights[q];
            for (long p = offsets[term]; p < offsets[term + 1]; p++) {
                long j = posting_documents[p];
                if (j >= i) row[j] += weight * posting_values[p];
            }
        }
    }
    for (long i = 0; i < count; i++) {
        rb_thread_check_ints();
        for (long j = i + 1; j < count; j++) MAT_AT(gram, j, i) = MAT_AT(gram, i, j);
    }

    ALLOCV_END(fill_buf);
    ALLOCV_END(values_buf);
    ALLOCV_END(documents_buf);
    ALLOCV_END(offsets_buf);
    ALLOCV_END(weights_buf);
    ALLOCV_END(terms_buf);
    ALLOCV_END(starts_buf);
    return rb_gram;
}

#define V_AT(v, n, r, c) ((v)[(size_t)(c) * (n) + (r)])

static double largest_magnitude(const double *values, size_t count)
{
    double largest = 0.0;
    for (size_t k = 0; k < count; k++) {
        double magnitude = fabs(values[k]);
        if (magnitude > largest) largest = magnitude;
    }
    return largest;
}

/*
 * A row that is far below the rounding error of the matrix counts as zero.
 * Otherwise rounding noise shrinks in each step until it is denormal, and
 * with -ffast-math a division by such a number can give NaN.
 */
static void tridiagonalize(double *v, size_t n, double *d, double *e)
{
    const double negligible = largest_magnitude(v, n * n) * DBL_EPSILON * DBL_EPSILON;
    for (size_t j = 0; j < n; j++) d[j] = V_AT(v, n, n - 1, j);

    for (size_t i = n - 1; i > 0; i--) {
        rb_thread_check_ints();
        double scale = 0.0;
        double h = 0.0;
        for (size_t k = 0; k < i; k++) scale += fabs(d[k]);

        if (scale <= negligible) {
            e[i] = 0.0;
            for (size_t j = 0; j < i; j++) {
                d[j] = V_AT(v, n, i - 1, j);
                V_AT(v, n, i, j) = 0.0;
                V_AT(v, n, j, i) = 0.0;
            }
            d[i] = h;
            continue;
        }

        for (size_t k = 0; k < i; k++) {
            d[k] /= scale;
            h += d[k] * d[k];
        }
        double f = d[i - 1];
        double g = sqrt(h);
        if (f > 0) g = -g;
        e[i] = scale * g;
        h -= f * g;
        d[i - 1] = f - g;
        for (size_t j = 0; j < i; j++) e[j] = 0.0;

        for (size_t j = 0; j < i; j++) {
            f = d[j];
            V_AT(v, n, j, i) = f;
            g = e[j] + V_AT(v, n, j, j) * f;
            double *column = &V_AT(v, n, 0, j);
            for (size_t k = j + 1; k <= i - 1; k++) {
                g += column[k] * d[k];
                e[k] += column[k] * f;
            }
            e[j] = g;
        }

        f = 0.0;
        for (size_t j = 0; j < i; j++) {
            e[j] /= h;
            f += e[j] * d[j];
        }
        double hh = f / (h + h);
        for (size_t j = 0; j < i; j++) e[j] -= hh * d[j];

        for (size_t j = 0; j < i; j++) {
            f = d[j];
            g = e[j];
            double *column = &V_AT(v, n, 0, j);
            for (size_t k = j; k <= i - 1; k++) column[k] -= (f * e[k] + g * d[k]);
            d[j] = V_AT(v, n, i - 1, j);
            V_AT(v, n, i, j) = 0.0;
        }
        d[i] = h;
    }

    for (size_t i = 0; i < n - 1; i++) {
        rb_thread_check_ints();
        V_AT(v, n, n - 1, i) = V_AT(v, n, i, i);
        V_AT(v, n, i, i) = 1.0;
        double h = d[i + 1];
        double *next = &V_AT(v, n, 0, i + 1);
        if (h != 0.0) {
            for (size_t k = 0; k <= i; k++) d[k] = next[k] / h;
            for (size_t j = 0; j <= i; j++) {
                double *column = &V_AT(v, n, 0, j);
                double g = 0.0;
                for (size_t k = 0; k <= i; k++) g += next[k] * column[k];
                for (size_t k = 0; k <= i; k++) column[k] -= g * d[k];
            }
        }
        for (size_t k = 0; k <= i; k++) next[k] = 0.0;
    }
    for (size_t j = 0; j < n; j++) {
        d[j] = V_AT(v, n, n - 1, j);
        V_AT(v, n, n - 1, j) = 0.0;
    }
    V_AT(v, n, n - 1, n - 1) = 1.0;
    e[0] = 0.0;
}

static int diagonalize(double *v, size_t n, double *d, double *e)
{
    for (size_t i = 1; i < n; i++) e[i - 1] = e[i];
    e[n - 1] = 0.0;

    double f = 0.0;
    double tst1 = 0.0;
    const double eps = pow(2.0, -52.0);

    for (size_t l = 0; l < n; l++) {
        rb_thread_check_ints();
        double magnitude = fabs(d[l]) + fabs(e[l]);
        if (magnitude > tst1) tst1 = magnitude;
        size_t m = l;
        while (m < n && fabs(e[m]) > eps * tst1) m++;
        if (m == n) m = n - 1;

        if (m > l) {
            int iterations = 0;
            do {
                if (++iterations > EIGEN_MAX_ITERATIONS) return 0;
                double g = d[l];
                double p = (d[l + 1] - g) / (2.0 * e[l]);
                double r = hypot(p, 1.0);
                if (p < 0) r = -r;
                d[l] = e[l] / (p + r);
                d[l + 1] = e[l] * (p + r);
                double dl1 = d[l + 1];
                double h = g - d[l];
                for (size_t i = l + 2; i < n; i++) d[i] -= h;
                f += h;

                p = d[m];
                double c = 1.0, c2 = 1.0, c3 = 1.0;
                double el1 = e[l + 1];
                double s = 0.0, s2 = 0.0;
                for (size_t step = m; step > l; step--) {
                    size_t i = step - 1;
                    c3 = c2;
                    c2 = c;
                    s2 = s;
                    g = c * e[i];
                    h = c * p;
                    r = hypot(p, e[i]);
                    e[i + 1] = s * r;
                    s = e[i] / r;
                    c = p / r;
                    p = c * d[i] - s * g;
                    d[i + 1] = h + s * (c * g + s * d[i]);
                    double *left = &V_AT(v, n, 0, i);
                    double *right = &V_AT(v, n, 0, i + 1);
                    for (size_t k = 0; k < n; k++) {
                        double kept = right[k];
                        right[k] = s * left[k] + c * kept;
                        left[k] = c * left[k] - s * kept;
                    }
                }
                p = -s * s2 * c3 * el1 * e[l] / dl1;
                e[l] = s * p;
                d[l] = c * p;
            } while (fabs(e[l]) > eps * tst1);
        }
        d[l] += f;
        e[l] = 0.0;
    }
    return 1;
}

static const double *sort_values;

static int compare_descending(const void *left, const void *right)
{
    double a = sort_values[*(const size_t *)left];
    double b = sort_values[*(const size_t *)right];
    if (a > b) return -1;
    if (a < b) return 1;
    return 0;
}

static void permute_rows(double *data, size_t n, const size_t *order)
{
    VALUE placed_buf, saved_buf;
    char *placed = ALLOCV_N(char, placed_buf, n);
    double *saved = ALLOCV_N(double, saved_buf, n);
    memset(placed, 0, n);
    for (size_t start = 0; start < n; start++) {
        if (placed[start] || order[start] == start) {
            placed[start] = 1;
            continue;
        }
        memcpy(saved, data + start * n, sizeof(double) * n);
        size_t current = start;
        while (order[current] != start) {
            memcpy(data + current * n, data + order[current] * n, sizeof(double) * n);
            placed[current] = 1;
            current = order[current];
        }
        memcpy(data + current * n, saved, sizeof(double) * n);
        placed[current] = 1;
    }
    ALLOCV_END(saved_buf);
    ALLOCV_END(placed_buf);
}

/*
 * matrix.symmetric_eigen -> [eigenvalues, eigenvectors]
 * Eigenvalues come in descending order. Row i of the eigenvectors matrix is
 * the unit eigenvector for eigenvalues[i]. Only the matrix values are read,
 * so the receiver must be symmetric.
 */
static VALUE rb_cmatrix_symmetric_eigen(VALUE self)
{
    CMatrix *m;
    GET_CMATRIX(self, m);
    if (m->rows != m->cols) rb_raise(rb_eArgError, "matrix must be square");

    size_t n = m->rows;
    CMatrix *vectors = cmatrix_alloc(n, n);
    VALUE rb_vectors = TypedData_Wrap_Struct(cClassifierMatrix, &cmatrix_type, vectors);
    VALUE rb_values = rb_ary_new_capa((long)n);
    if (n == 0) return rb_assoc_new(rb_values, rb_vectors);

    memcpy(vectors->data, m->data, sizeof(double) * n * n);
    VALUE d_buf, e_buf, order_buf;
    double *d = ALLOCV_N(double, d_buf, n);
    double *e = ALLOCV_N(double, e_buf, n);
    size_t *order = ALLOCV_N(size_t, order_buf, n);

    tridiagonalize(vectors->data, n, d, e);
    if (!diagonalize(vectors->data, n, d, e)) {
        ALLOCV_END(order_buf);
        ALLOCV_END(e_buf);
        ALLOCV_END(d_buf);
        rb_raise(rb_eRuntimeError, "symmetric eigendecomposition did not converge");
    }

    for (size_t i = 0; i < n; i++) order[i] = i;
    sort_values = d;
    qsort(order, n, sizeof(size_t), compare_descending);
    permute_rows(vectors->data, n, order);
    for (size_t i = 0; i < n; i++) rb_ary_push(rb_values, DBL2NUM(d[order[i]]));

    ALLOCV_END(order_buf);
    ALLOCV_END(e_buf);
    ALLOCV_END(d_buf);
    return rb_assoc_new(rb_values, rb_vectors);
}

/*
 * matrix.scaled_rows(indices, scales) -> Matrix
 * Row r of the result is row indices[r] of the receiver times scales[r].
 */
static VALUE rb_cmatrix_scaled_rows(VALUE self, VALUE rb_indices, VALUE rb_scales)
{
    CMatrix *m;
    GET_CMATRIX(self, m);
    Check_Type(rb_indices, T_ARRAY);
    Check_Type(rb_scales, T_ARRAY);
    long count = RARRAY_LEN(rb_indices);
    if (RARRAY_LEN(rb_scales) != count) {
        rb_raise(rb_eArgError, "indices and scales must have the same length");
    }

    /* Keep the converted indexes in a hidden String buffer. Unlike ALLOCV, it
     * needs no cleanup when converting an index or a scale raises. */
    long slots = count > 0 ? count : 1;
    if ((size_t)slots > LONG_MAX / sizeof(long)) rb_raise(rb_eNoMemError, "failed to allocate memory");
    VALUE sources_buf = rb_str_tmp_new((long)(sizeof(long) * (size_t)slots));
    for (long r = 0; r < count; r++) {
        long source = NUM2LONG(rb_ary_entry(rb_indices, r));
        ((long *)RSTRING_PTR(sources_buf))[r] = source;
        if (source < 0 || (size_t)source >= m->rows) {
            rb_raise(rb_eIndexError, "row index out of bounds");
        }
    }

    CMatrix *result = cmatrix_alloc((size_t)count, m->cols);
    VALUE rb_result = TypedData_Wrap_Struct(cClassifierMatrix, &cmatrix_type, result);
    for (long r = 0; r < count; r++) {
        double scale = NUM2DBL(rb_ary_entry(rb_scales, r));
        long source = ((const long *)RSTRING_PTR(sources_buf))[r];
        double *from = m->data + (size_t)source * m->cols;
        double *to = result->data + (size_t)r * m->cols;
        for (size_t c = 0; c < m->cols; c++) to[c] = from[c] * scale;
    }
    RB_GC_GUARD(sources_buf);
    return rb_result;
}

void Init_eigen(void)
{
    rb_define_singleton_method(cClassifierMatrix, "sparse_gram", rb_cmatrix_s_sparse_gram, 2);
    rb_define_method(cClassifierMatrix, "symmetric_eigen", rb_cmatrix_symmetric_eigen, 0);
    rb_define_method(cClassifierMatrix, "scaled_rows", rb_cmatrix_scaled_rows, 2);
}
