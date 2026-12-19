/*
 * svd.c
 * Jacobi SVD implementation for Classifier native linear algebra
 *
 * This is a port of the pure Ruby SVD implementation from
 * lib/classifier/extensions/vector.rb
 */

#include "linalg.h"

#define SVD_MAX_SWEEPS 20
#define SVD_CONVERGENCE_THRESHOLD 0.001

/* Helper: Create identity matrix */
static CMatrix *cmatrix_identity(size_t n)
{
    CMatrix *m = cmatrix_alloc(n, n);
    for (size_t i = 0; i < n; i++) {
        MAT_AT(m, i, i) = 1.0;
    }
    return m;
}

/* Helper: Clone a matrix */
static CMatrix *cmatrix_clone(CMatrix *m)
{
    CMatrix *result = cmatrix_alloc(m->rows, m->cols);
    memcpy(result->data, m->data, m->rows * m->cols * sizeof(double));
    return result;
}

/* Helper: Apply Jacobi rotation to matrix Q and accumulator V */
static void apply_jacobi_rotation(CMatrix *q, CMatrix *v, size_t p, size_t r,
                                   double cosine, double sine)
{
    size_t n = q->rows;

    /* Apply rotation to Q: Q = R^T * Q * R */
    /* First: Q = Q * R (affects columns p and r) */
    for (size_t i = 0; i < n; i++) {
        double qip = MAT_AT(q, i, p);
        double qir = MAT_AT(q, i, r);
        MAT_AT(q, i, p) = cosine * qip + sine * qir;
        MAT_AT(q, i, r) = cosine * qir - sine * qip;
    }

    /* Second: Q = R^T * Q (affects rows p and r) */
    for (size_t j = 0; j < n; j++) {
        double qpj = MAT_AT(q, p, j);
        double qrj = MAT_AT(q, r, j);
        MAT_AT(q, p, j) = cosine * qpj + sine * qrj;
        MAT_AT(q, r, j) = cosine * qrj - sine * qpj;
    }

    /* Accumulate rotation in V: V = V * R */
    for (size_t i = 0; i < v->rows; i++) {
        double vip = MAT_AT(v, i, p);
        double vir = MAT_AT(v, i, r);
        MAT_AT(v, i, p) = cosine * vip + sine * vir;
        MAT_AT(v, i, r) = cosine * vir - sine * vip;
    }
}

/* Working memory of one jacobi_svd call. Everything still set when the call
 * ends, normally or by an exception, is freed by jacobi_svd_release. */
typedef struct {
    CMatrix *a;
    CMatrix **u_out;
    CMatrix **v_out;
    CVector **s_out;
    CMatrix *transpose;
    CMatrix *work_matrix;
    CMatrix *q;
    CMatrix *v;
    CMatrix *prev_q;
    CVector *s;
    CMatrix *s_inv;
    CMatrix *source;
    CMatrix *temp;
    CMatrix *u;
} JacobiSvd;

static void release_matrix(CMatrix **matrix)
{
    cmatrix_free(*matrix);
    *matrix = NULL;
}

static VALUE jacobi_svd_release(VALUE argument)
{
    JacobiSvd *svd = (JacobiSvd *)argument;

    release_matrix(&svd->transpose);
    release_matrix(&svd->work_matrix);
    release_matrix(&svd->q);
    release_matrix(&svd->v);
    release_matrix(&svd->prev_q);
    cvector_free(svd->s);
    svd->s = NULL;
    release_matrix(&svd->s_inv);
    release_matrix(&svd->source);
    release_matrix(&svd->temp);
    release_matrix(&svd->u);
    return Qnil;
}

static VALUE jacobi_svd_body(VALUE argument)
{
    JacobiSvd *svd = (JacobiSvd *)argument;
    CMatrix *a = svd->a;
    size_t m = a->rows;
    size_t n = a->cols;
    int transposed = 0;

    /* Ensure we work with a "tall" matrix for numerical stability */
    if (m >= n) {
        /* A^T * A */
        svd->transpose = cmatrix_transpose(a);
        svd->work_matrix = cmatrix_multiply(svd->transpose, a);
    } else {
        /* A * A^T */
        svd->transpose = cmatrix_transpose(a);
        svd->work_matrix = cmatrix_multiply(a, svd->transpose);
        transposed = 1;
    }
    release_matrix(&svd->transpose);

    size_t size = svd->work_matrix->rows;  /* This is min(m, n) effectively */
    svd->q = cmatrix_clone(svd->work_matrix);
    svd->v = cmatrix_identity(size);
    CMatrix *q = svd->q;
    CMatrix *v = svd->v;

    /* Jacobi iteration */
    for (int sweep = 0; sweep < SVD_MAX_SWEEPS; sweep++) {
        rb_thread_check_ints();
        /* Apply rotations to diagonalize Q. Write the bound as p + 1 < size,
         * not p < size - 1: size_t is unsigned, so size - 1 wraps to SIZE_MAX
         * when size is 0 (a matrix with no rows or no columns), and the loop
         * would never end. */
        for (size_t p = 0; p + 1 < size; p++) {
            rb_thread_check_ints();
            for (size_t r = p + 1; r < size; r++) {
                double qpr = MAT_AT(q, p, r);
                double qpp = MAT_AT(q, p, p);
                double qrr = MAT_AT(q, r, r);

                /* Compute rotation angle */
                double numerator = 2.0 * qpr;
                double denominator = qpp - qrr;
                double angle;

                if (fabs(denominator) < CLASSIFIER_EPSILON) {
                    angle = (numerator >= 0) ? M_PI / 4.0 : -M_PI / 4.0;
                } else {
                    angle = atan(numerator / denominator) / 2.0;
                }

                double cosine = cos(angle);
                double sine = sin(angle);

                apply_jacobi_rotation(q, v, p, r, cosine, sine);
            }
        }

        /* Check for convergence */
        if (sweep == 0) {
            svd->prev_q = cmatrix_clone(q);
        } else {
            CMatrix *prev_q = svd->prev_q;
            double sum_diff = 0.0;
            for (size_t i = 0; i < size; i++) {
                double diff = fabs(MAT_AT(q, i, i) - MAT_AT(prev_q, i, i));
                if (diff > SVD_CONVERGENCE_THRESHOLD) {
                    sum_diff += diff;
                }
            }

            /* Update prev_q for next iteration */
            memcpy(prev_q->data, q->data, size * size * sizeof(double));

            if (sum_diff <= SVD_CONVERGENCE_THRESHOLD) {
                break;
            }
        }
    }

    release_matrix(&svd->prev_q);

    /* Extract singular values (sqrt of diagonal elements of Q) */
    svd->s = cvector_alloc(size);
    CVector *s = svd->s;
    for (size_t i = 0; i < size; i++) {
        double val = MAT_AT(q, i, i);
        s->data[i] = (val > 0) ? sqrt(val) : 0.0;
    }

    /* Compute U = A * V * S^(-1) or handle transposed case */
    /* Create S^(-1) diagonal matrix */
    svd->s_inv = cmatrix_alloc(size, size);
    for (size_t i = 0; i < size; i++) {
        double sv = s->data[i];
        MAT_AT(svd->s_inv, i, i) = (sv > CLASSIFIER_EPSILON) ? (1.0 / sv) : 0.0;
    }

    svd->source = transposed ? cmatrix_transpose(a) : cmatrix_clone(a);

    /* U = source * V * S^(-1) */
    svd->temp = cmatrix_multiply(svd->source, v);
    svd->u = cmatrix_multiply(svd->temp, svd->s_inv);

    /* Hand the results to the caller; jacobi_svd_release frees the rest */
    *svd->u_out = svd->u;
    *svd->v_out = svd->v;
    *svd->s_out = svd->s;
    svd->u = NULL;
    svd->v = NULL;
    svd->s = NULL;
    return Qnil;
}

/*
 * Jacobi SVD decomposition
 *
 * Computes A = U * S * V^T where:
 * - U is m x m orthogonal
 * - S is m x n diagonal (returned as vector of singular values)
 * - V is n x n orthogonal
 *
 * Based on one-sided Jacobi algorithm from vector.rb
 *
 * The outputs are set only when the decomposition finishes. If an
 * allocation raises, the working matrices are freed and the outputs are
 * left unchanged.
 */
void jacobi_svd(CMatrix *a, CMatrix **u_out, CMatrix **v_out, CVector **s_out)
{
    JacobiSvd svd = {
        .a = a,
        .u_out = u_out,
        .v_out = v_out,
        .s_out = s_out,
    };

    rb_ensure(jacobi_svd_body, (VALUE)&svd, jacobi_svd_release, (VALUE)&svd);
}

/* Ruby wrapper: Matrix#SV_decomp */
static VALUE rb_cmatrix_sv_decomp(int argc, VALUE *argv, VALUE self)
{
    CMatrix *m;
    GET_CMATRIX(self, m);

    /* Optional max_sweeps argument (ignored for now, using default) */
    (void)argc;
    (void)argv;

    CMatrix *u, *v;
    CVector *s;
    VALUE rb_u = TypedData_Wrap_Struct(cClassifierMatrix, &cmatrix_type, NULL);
    VALUE rb_v = TypedData_Wrap_Struct(cClassifierMatrix, &cmatrix_type, NULL);
    VALUE rb_s = TypedData_Wrap_Struct(cClassifierVector, &cvector_type, NULL);

    jacobi_svd(m, &u, &v, &s);
    RTYPEDDATA_DATA(rb_u) = u;
    RTYPEDDATA_DATA(rb_v) = v;
    RTYPEDDATA_DATA(rb_s) = s;

    return rb_ary_new_from_args(3, rb_u, rb_v, rb_s);
}

void Init_svd(void)
{
    rb_define_method(cClassifierMatrix, "SV_decomp", rb_cmatrix_sv_decomp, -1);
    rb_define_alias(cClassifierMatrix, "svd", "SV_decomp");
}
