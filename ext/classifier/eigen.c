/*
 * Sparse Gram matrix and symmetric eigendecomposition for LSI.
 *
 * sparse_gram builds the document-by-document matrix A^T A directly from
 * sparse document vectors, so no dense term-by-document matrix is needed.
 * symmetric_eigen uses Householder tridiagonalization followed by the
 * implicit QL algorithm (EISPACK tred2/tql2).
 */

#include "linalg.h"

#define EIGEN_MAX_ITERATIONS 64

typedef struct {
    long *indices;
    double *values;
    long length;
} SparseColumn;

static void free_sparse_columns(SparseColumn *columns, long count)
{
    for (long i = 0; i < count; i++) {
        free(columns[i].indices);
        free(columns[i].values);
    }
    free(columns);
}

static SparseColumn *read_sparse_columns(VALUE rb_indices, VALUE rb_values, long count, long *term_count)
{
    SparseColumn *columns = calloc((size_t)count, sizeof(SparseColumn));
    if (!columns) rb_raise(rb_eNoMemError, "failed to allocate sparse columns");

    *term_count = 0;
    for (long j = 0; j < count; j++) {
        VALUE indices = rb_ary_entry(rb_indices, j);
        VALUE values = rb_ary_entry(rb_values, j);
        Check_Type(indices, T_ARRAY);
        Check_Type(values, T_ARRAY);
        long length = RARRAY_LEN(indices);
        if (RARRAY_LEN(values) != length) {
            free_sparse_columns(columns, count);
            rb_raise(rb_eArgError, "indices and values must have the same length");
        }
        columns[j].length = length;
        columns[j].indices = malloc(sizeof(long) * (size_t)(length > 0 ? length : 1));
        columns[j].values = malloc(sizeof(double) * (size_t)(length > 0 ? length : 1));
        for (long a = 0; a < length; a++) {
            long term = NUM2LONG(rb_ary_entry(indices, a));
            if (term < 0) {
                free_sparse_columns(columns, count);
                rb_raise(rb_eArgError, "term indices must not be negative");
            }
            columns[j].indices[a] = term;
            columns[j].values[a] = NUM2DBL(rb_ary_entry(values, a));
            if (term + 1 > *term_count) *term_count = term + 1;
        }
    }
    return columns;
}

/*
 * Matrix.sparse_gram(indices, values) -> Matrix
 * indices[j] and values[j] hold the nonzero entries of document j.
 * The result is the symmetric matrix of document dot products.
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
    SparseColumn *columns = read_sparse_columns(rb_indices, rb_values, count, &term_count);

    long *offsets = calloc((size_t)term_count + 1, sizeof(long));
    long total = 0;
    for (long j = 0; j < count; j++) {
        for (long a = 0; a < columns[j].length; a++) offsets[columns[j].indices[a] + 1]++;
        total += columns[j].length;
    }
    for (long t = 0; t < term_count; t++) offsets[t + 1] += offsets[t];

    long *posting_documents = malloc(sizeof(long) * (size_t)(total > 0 ? total : 1));
    double *posting_values = malloc(sizeof(double) * (size_t)(total > 0 ? total : 1));
    long *fill = malloc(sizeof(long) * (size_t)(term_count > 0 ? term_count : 1));
    memcpy(fill, offsets, sizeof(long) * (size_t)term_count);
    for (long j = 0; j < count; j++) {
        for (long a = 0; a < columns[j].length; a++) {
            long term = columns[j].indices[a];
            posting_documents[fill[term]] = j;
            posting_values[fill[term]] = columns[j].values[a];
            fill[term]++;
        }
    }
    free(fill);

    CMatrix *gram = cmatrix_alloc((size_t)count, (size_t)count);
    for (long i = 0; i < count; i++) {
        double *row = gram->data + (size_t)i * (size_t)count;
        for (long a = 0; a < columns[i].length; a++) {
            long term = columns[i].indices[a];
            double weight = columns[i].values[a];
            for (long p = offsets[term]; p < offsets[term + 1]; p++) {
                long j = posting_documents[p];
                if (j >= i) row[j] += weight * posting_values[p];
            }
        }
    }
    for (long i = 0; i < count; i++) {
        for (long j = i + 1; j < count; j++) MAT_AT(gram, j, i) = MAT_AT(gram, i, j);
    }

    free(posting_documents);
    free(posting_values);
    free(offsets);
    free_sparse_columns(columns, count);

    return TypedData_Wrap_Struct(cClassifierMatrix, &cmatrix_type, gram);
}

#define V_AT(v, n, r, c) ((v)[(size_t)(c) * (n) + (r)])

static void tridiagonalize(double *v, size_t n, double *d, double *e)
{
    for (size_t j = 0; j < n; j++) d[j] = V_AT(v, n, n - 1, j);

    for (size_t i = n - 1; i > 0; i--) {
        double scale = 0.0;
        double h = 0.0;
        for (size_t k = 0; k < i; k++) scale += fabs(d[k]);

        if (scale == 0.0) {
            e[i] = d[i - 1];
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
    char *placed = calloc(n, 1);
    double *saved = malloc(sizeof(double) * n);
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
    free(saved);
    free(placed);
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
    double *d = malloc(sizeof(double) * n);
    double *e = malloc(sizeof(double) * n);
    size_t *order = malloc(sizeof(size_t) * n);

    tridiagonalize(vectors->data, n, d, e);
    if (!diagonalize(vectors->data, n, d, e)) {
        free(d);
        free(e);
        free(order);
        rb_raise(rb_eRuntimeError, "symmetric eigendecomposition did not converge");
    }

    for (size_t i = 0; i < n; i++) order[i] = i;
    sort_values = d;
    qsort(order, n, sizeof(size_t), compare_descending);
    permute_rows(vectors->data, n, order);
    for (size_t i = 0; i < n; i++) rb_ary_push(rb_values, DBL2NUM(d[order[i]]));

    free(d);
    free(e);
    free(order);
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

    for (long r = 0; r < count; r++) {
        long source = NUM2LONG(rb_ary_entry(rb_indices, r));
        if (source < 0 || (size_t)source >= m->rows) rb_raise(rb_eIndexError, "row index out of bounds");
    }

    CMatrix *result = cmatrix_alloc((size_t)count, m->cols);
    for (long r = 0; r < count; r++) {
        size_t source = (size_t)NUM2LONG(rb_ary_entry(rb_indices, r));
        double scale = NUM2DBL(rb_ary_entry(rb_scales, r));
        double *from = m->data + source * m->cols;
        double *to = result->data + (size_t)r * m->cols;
        for (size_t c = 0; c < m->cols; c++) to[c] = from[c] * scale;
    }
    return TypedData_Wrap_Struct(cClassifierMatrix, &cmatrix_type, result);
}

void Init_eigen(void)
{
    rb_define_singleton_method(cClassifierMatrix, "sparse_gram", rb_cmatrix_s_sparse_gram, 2);
    rb_define_method(cClassifierMatrix, "symmetric_eigen", rb_cmatrix_symmetric_eigen, 0);
    rb_define_method(cClassifierMatrix, "scaled_rows", rb_cmatrix_scaled_rows, 2);
}
