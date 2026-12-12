/*
 * incremental_svd.c
 * Native C implementation of Brand's incremental SVD operations
 *
 * Provides fast matrix operations for:
 * - Matrix column extension
 * - Vertical stacking (vstack)
 * - Vector subtraction
 * - Batch document projection
 */

#include "linalg.h"

/*
 * Extend a matrix with a new column
 * Returns a new matrix [M | col] with one additional column
 */
CMatrix *cmatrix_extend_column(CMatrix *m, CVector *col)
{
    if (m->rows != col->size) {
        rb_raise(rb_eArgError,
                 "Matrix rows (%ld) must match vector size (%ld)",
                 (long)m->rows, (long)col->size);
    }

    CMatrix *result = cmatrix_alloc(m->rows, m->cols + 1);

    for (size_t i = 0; i < m->rows; i++) {
        memcpy(&MAT_AT(result, i, 0), &MAT_AT(m, i, 0), m->cols * sizeof(double));
        MAT_AT(result, i, m->cols) = col->data[i];
    }

    return result;
}

/*
 * Vertically stack two matrices
 * Returns a new matrix [top; bottom]
 */
CMatrix *cmatrix_vstack(CMatrix *top, CMatrix *bottom)
{
    if (top->cols != bottom->cols) {
        rb_raise(rb_eArgError,
                 "Matrices must have same column count: %ld vs %ld",
                 (long)top->cols, (long)bottom->cols);
    }

    size_t new_rows = top->rows + bottom->rows;
    CMatrix *result = cmatrix_alloc(new_rows, top->cols);

    memcpy(result->data, top->data, top->rows * top->cols * sizeof(double));
    memcpy(result->data + top->rows * top->cols,
           bottom->data,
           bottom->rows * bottom->cols * sizeof(double));

    return result;
}

/*
 * Vector subtraction: a - b
 */
CVector *cvector_subtract(CVector *a, CVector *b)
{
    if (a->size != b->size) {
        rb_raise(rb_eArgError,
                 "Vector sizes must match: %ld vs %ld",
                 (long)a->size, (long)b->size);
    }

    CVector *result = cvector_alloc(a->size);
    for (size_t i = 0; i < a->size; i++) {
        result->data[i] = a->data[i] - b->data[i];
    }
    return result;
}

/*
 * Project one vector onto U matrix
 * Computes lsi = U^T * raw
 * This is the most performance-critical operation for incremental updates
 */
static void cvector_project(CMatrix *u, CVector *raw, CVector *lsi)
{
    size_t m = u->rows;    /* vocabulary size */
    size_t k = u->cols;    /* rank */

    for (size_t j = 0; j < k; j++) {
        double sum = 0.0;
        for (size_t i = 0; i < m; i++) {
            sum += MAT_AT(u, i, j) * raw->data[i];
        }
        lsi->data[j] = sum;
    }
}

/*
 * Build the K matrix for Brand's algorithm when rank grows
 * K = | diag(s)  m_vec |
 *     |   0     p_norm |
 */
static CMatrix *build_k_matrix_with_growth(CVector *s, CVector *m_vec, double p_norm)
{
    size_t k = s->size;
    CMatrix *result = cmatrix_alloc(k + 1, k + 1);

    /* First k rows: diagonal s values and m_vec in last column */
    for (size_t i = 0; i < k; i++) {
        MAT_AT(result, i, i) = s->data[i];
        MAT_AT(result, i, k) = m_vec->data[i];
    }

    /* Last row: zeros except p_norm in last position */
    MAT_AT(result, k, k) = p_norm;

    return result;
}

typedef struct {
    CMatrix *u;
    CVector *s;
    CVector *c;
    int max_rank;
    double epsilon;
    CVector *m_vec;
    CVector *u_times_m;
    CVector *p;
    CVector *p_hat;
    CMatrix *k_mat;
    CMatrix *u_prime;
    CMatrix *v_prime;
    CVector *s_prime;
    CMatrix *u_extended;
} IncrementalUpdate;

static void release_vector(CVector **vector)
{
    cvector_free(*vector);
    *vector = NULL;
}

static void release_matrix(CMatrix **matrix)
{
    cmatrix_free(*matrix);
    *matrix = NULL;
}

static VALUE incremental_update_release(VALUE argument)
{
    IncrementalUpdate *update = (IncrementalUpdate *)argument;

    release_vector(&update->m_vec);
    release_vector(&update->u_times_m);
    release_vector(&update->p);
    release_vector(&update->p_hat);
    release_matrix(&update->k_mat);
    release_matrix(&update->u_prime);
    release_matrix(&update->v_prime);
    release_vector(&update->s_prime);
    release_matrix(&update->u_extended);
    return Qnil;
}

/*
 * Perform one incremental SVD update using Brand's algorithm
 *
 * Returns [new_u, new_singular_values]. Each result is wrapped in its
 * Ruby object before it is filled. incremental_update_release frees the
 * temporaries on every exit path.
 */
static VALUE incremental_update_body(VALUE argument)
{
    IncrementalUpdate *update = (IncrementalUpdate *)argument;
    CMatrix *u = update->u;
    CVector *s = update->s;
    CVector *c = update->c;
    size_t m = u->rows;
    size_t k = u->cols;
    VALUE rb_u_new = TypedData_Wrap_Struct(cClassifierMatrix, &cmatrix_type, NULL);
    VALUE rb_s_new = TypedData_Wrap_Struct(cClassifierVector, &cvector_type, NULL);

    /* Step 1: Project c onto column space of U */
    /* m_vec = U^T * c */
    update->m_vec = cvector_alloc(k);
    cvector_project(u, c, update->m_vec);

    /* Step 2: Compute residual p = c - U * m_vec */
    update->u_times_m = cmatrix_multiply_vector(u, update->m_vec);
    update->p = cvector_subtract(c, update->u_times_m);
    double p_norm = cvector_magnitude(update->p);

    release_vector(&update->u_times_m);

    if (p_norm <= update->epsilon) {
        /* Vector in span - use simpler update */
        /* For now, just return unchanged (projection handles this) */
        CMatrix *u_copy = cmatrix_alloc(u->rows, u->cols);
        RTYPEDDATA_DATA(rb_u_new) = u_copy;
        memcpy(u_copy->data, u->data, u->rows * u->cols * sizeof(double));
        CVector *s_copy = cvector_alloc(s->size);
        RTYPEDDATA_DATA(rb_s_new) = s_copy;
        memcpy(s_copy->data, s->data, s->size * sizeof(double));
        return rb_ary_new_from_args(2, rb_u_new, rb_s_new);
    }

    /* New direction found - rank may increase */

    /* Step 3: Normalize residual */
    update->p_hat = cvector_alloc(m);
    double inv_p_norm = 1.0 / p_norm;
    for (size_t i = 0; i < m; i++) {
        update->p_hat->data[i] = update->p->data[i] * inv_p_norm;
    }

    /* Step 4: Build K matrix */
    update->k_mat = build_k_matrix_with_growth(s, update->m_vec, p_norm);

    /* Step 5: SVD of K matrix */
    jacobi_svd(update->k_mat, &update->u_prime, &update->v_prime, &update->s_prime);
    release_matrix(&update->k_mat);
    release_matrix(&update->v_prime);

    /* Step 6: Update U = [U | p_hat] * U' */
    update->u_extended = cmatrix_extend_column(u, update->p_hat);
    CMatrix *u_new = cmatrix_multiply(update->u_extended, update->u_prime);
    RTYPEDDATA_DATA(rb_u_new) = u_new;
    release_matrix(&update->u_extended);
    release_matrix(&update->u_prime);
    release_vector(&update->p_hat);

    CVector *s_new = update->s_prime;
    RTYPEDDATA_DATA(rb_s_new) = s_new;
    update->s_prime = NULL;

    /* Truncate if needed */
    if (s_new->size > (size_t)update->max_rank) {
        size_t max_rank = (size_t)update->max_rank;

        /* Create truncated U (keep first max_rank columns) */
        CMatrix *u_trunc = cmatrix_alloc(u_new->rows, max_rank);
        for (size_t i = 0; i < u_new->rows; i++) {
            memcpy(&MAT_AT(u_trunc, i, 0), &MAT_AT(u_new, i, 0),
                   max_rank * sizeof(double));
        }
        RTYPEDDATA_DATA(rb_u_new) = u_trunc;
        cmatrix_free(u_new);

        /* Truncate singular values */
        CVector *s_trunc = cvector_alloc(max_rank);
        memcpy(s_trunc->data, s_new->data, max_rank * sizeof(double));
        RTYPEDDATA_DATA(rb_s_new) = s_trunc;
        cvector_free(s_new);
    }

    return rb_ary_new_from_args(2, rb_u_new, rb_s_new);
}

/* ========== Ruby Wrappers ========== */

/*
 * Matrix.extend_column(matrix, vector)
 * Returns [matrix | vector]
 */
static VALUE rb_cmatrix_extend_column(VALUE klass, VALUE rb_matrix, VALUE rb_vector)
{
    CMatrix *m;
    CVector *v;

    GET_CMATRIX(rb_matrix, m);
    GET_CVECTOR(rb_vector, v);

    CMatrix *result = cmatrix_extend_column(m, v);
    return TypedData_Wrap_Struct(klass, &cmatrix_type, result);

    (void)klass;
}

/*
 * Matrix.vstack(top, bottom)
 * Vertically stack two matrices
 */
static VALUE rb_cmatrix_vstack(VALUE klass, VALUE rb_top, VALUE rb_bottom)
{
    CMatrix *top, *bottom;

    GET_CMATRIX(rb_top, top);
    GET_CMATRIX(rb_bottom, bottom);

    CMatrix *result = cmatrix_vstack(top, bottom);
    return TypedData_Wrap_Struct(klass, &cmatrix_type, result);

    (void)klass;
}

/*
 * Matrix.zeros(rows, cols)
 * Create a zero matrix
 */
static VALUE rb_cmatrix_zeros(VALUE klass, VALUE rb_rows, VALUE rb_cols)
{
    const char *negative_message = "Matrix.zeros dimensions must be non-negative";
    size_t rows = linalg_non_negative_size(rb_rows, negative_message);
    size_t cols = linalg_non_negative_size(rb_cols, negative_message);

    if (cols != 0 && rows > SIZE_MAX / sizeof(double) / cols) {
        rb_raise(rb_eArgError,
                 "Matrix.zeros dimensions are too large: %"PRIuSIZE" x %"PRIuSIZE,
                 rows, cols);
    }

    CMatrix *result = cmatrix_alloc(rows, cols);
    return TypedData_Wrap_Struct(klass, &cmatrix_type, result);

    (void)klass;
}

/*
 * Vector#-(other)
 * Vector subtraction
 */
static VALUE rb_cvector_subtract(VALUE self, VALUE other)
{
    CVector *a, *b;

    GET_CVECTOR(self, a);

    if (rb_obj_is_kind_of(other, cClassifierVector)) {
        GET_CVECTOR(other, b);
        CVector *result = cvector_subtract(a, b);
        return TypedData_Wrap_Struct(cClassifierVector, &cvector_type, result);
    }

    rb_raise(rb_eTypeError, "Cannot subtract %s from Vector",
             rb_obj_classname(other));
    return Qnil;
}

/*
 * Matrix#batch_project(vectors_array)
 * Project multiple vectors onto this matrix (as U)
 * Returns array of projected vectors
 *
 * This is the high-performance batch operation for re-projecting documents
 */
static VALUE rb_cmatrix_batch_project(VALUE self, VALUE rb_vectors)
{
    CMatrix *u;
    GET_CMATRIX(self, u);

    Check_Type(rb_vectors, T_ARRAY);
    long num_vectors = RARRAY_LEN(rb_vectors);

    if (num_vectors == 0) {
        return rb_ary_new();
    }

    for (long i = 0; i < num_vectors; i++) {
        if (!rb_obj_is_kind_of(rb_ary_entry(rb_vectors, i), cClassifierVector)) {
            rb_raise(rb_eTypeError, "Expected array of Vectors");
        }
    }

    VALUE result = rb_ary_new_capa(num_vectors);
    for (long i = 0; i < num_vectors; i++) {
        CVector *raw;
        CVector *lsi;
        GET_CVECTOR(rb_ary_entry(rb_vectors, i), raw);
        if (raw->size != u->rows) {
            rb_raise(rb_eArgError,
                     "Vector %ld size (%ld) must match matrix rows (%ld)",
                     i, (long)raw->size, (long)u->rows);
        }

        rb_ary_push(result, cvector_wrap_new(cClassifierVector, u->cols, &lsi));
        cvector_project(u, raw, lsi);
    }

    return result;
}

/*
 * Matrix#incremental_svd_update(singular_values, new_vector, max_rank, epsilon)
 * Perform one Brand's incremental SVD update
 * Returns [new_u, new_singular_values]
 */
static VALUE rb_cmatrix_incremental_update(VALUE self, VALUE rb_s, VALUE rb_c,
                                            VALUE rb_max_rank, VALUE rb_epsilon)
{
    CMatrix *u;
    CVector *s, *c;

    GET_CMATRIX(self, u);
    GET_CVECTOR(rb_s, s);
    GET_CVECTOR(rb_c, c);

    if (s->size != u->cols) {
        rb_raise(rb_eArgError,
                 "singular_values size (%"PRIuSIZE") must equal column count (%"PRIuSIZE")",
                 s->size, u->cols);
    }
    if (c->size != u->rows) {
        rb_raise(rb_eArgError,
                 "new_vector size (%"PRIuSIZE") must equal row count (%"PRIuSIZE")",
                 c->size, u->rows);
    }

    IncrementalUpdate update = {
        .u = u,
        .s = s,
        .c = c,
        .max_rank = NUM2INT(rb_max_rank),
        .epsilon = NUM2DBL(rb_epsilon),
    };

    return rb_ensure(incremental_update_body, (VALUE)&update,
                     incremental_update_release, (VALUE)&update);
}

void Init_incremental_svd(void)
{
    /* Matrix class methods for incremental SVD */
    rb_define_singleton_method(cClassifierMatrix, "extend_column",
                               rb_cmatrix_extend_column, 2);
    rb_define_singleton_method(cClassifierMatrix, "vstack",
                               rb_cmatrix_vstack, 2);
    rb_define_singleton_method(cClassifierMatrix, "zeros",
                               rb_cmatrix_zeros, 2);

    /* Instance methods */
    rb_define_method(cClassifierMatrix, "batch_project",
                     rb_cmatrix_batch_project, 1);
    rb_define_method(cClassifierMatrix, "incremental_svd_update",
                     rb_cmatrix_incremental_update, 4);

    /* Vector subtraction */
    rb_define_method(cClassifierVector, "-", rb_cvector_subtract, 1);
}
