/*
 * Fuzz Classifier::Linalg matrix, vector, and SVD entry points.
 * Input bytes choose small dimensions and fill values, then the harness
 * calls the same C extension methods Ruby callers use.
 */

#include <ruby.h>
#include <stdint.h>
#include <string.h>

enum { MAX_DIM = 6 };

void Init_classifier_ext(void);

static VALUE matrix_class;
static VALUE vector_class;
static int ruby_ready = 0;

static VALUE protect_funcall(VALUE args)
{
    VALUE recv = rb_ary_entry(args, 0);
    VALUE mid = rb_ary_entry(args, 1);
    VALUE argv = rb_ary_entry(args, 2);
    long argc = RARRAY_LEN(argv);
    VALUE *ptr = argc > 0 ? RARRAY_PTR(argv) : NULL;
    return rb_funcallv(recv, SYM2ID(mid), (int)argc, ptr);
}

static VALUE call_protected(VALUE recv, ID mid, int argc, const VALUE *argv)
{
    VALUE args = rb_ary_new_from_args(3, recv, ID2SYM(mid), rb_ary_new_from_values(argc, argv));
    int state = 0;
    VALUE result = rb_protect(protect_funcall, args, &state);
    if (state) {
        rb_set_errinfo(Qnil);
        return Qnil;
    }
    return result;
}

static double next_double(const uint8_t *data, size_t size, size_t *offset)
{
    unsigned char bytes[8] = {0};
    size_t i;
    double value;

    for (i = 0; i < 8 && *offset < size; i++, (*offset)++) {
        bytes[i] = data[*offset];
    }
    memcpy(&value, bytes, sizeof(value));
    if (value != value || value > 1.0e6 || value < -1.0e6) {
        value = (double)((int)bytes[0] - 128) / 16.0;
    }
    return value;
}

static VALUE build_matrix(size_t rows, size_t cols, const uint8_t *data, size_t size, size_t *offset)
{
    VALUE matrix;
    VALUE args[2];
    size_t i;
    size_t j;

    args[0] = SIZET2NUM(rows);
    args[1] = SIZET2NUM(cols);
    matrix = call_protected(matrix_class, rb_intern("zeros"), 2, args);
    if (NIL_P(matrix)) {
        return Qnil;
    }

    for (i = 0; i < rows; i++) {
        for (j = 0; j < cols; j++) {
            VALUE set_args[3];
            set_args[0] = SIZET2NUM(i);
            set_args[1] = SIZET2NUM(j);
            set_args[2] = DBL2NUM(next_double(data, size, offset));
            (void)call_protected(matrix, rb_intern("[]="), 3, set_args);
        }
    }
    return matrix;
}

int LLVMFuzzerInitialize(int *argc, char ***argv)
{
    ruby_sysinit(argc, argv);
    {
        RUBY_INIT_STACK;
        ruby_init();
    }
    ruby_init_loadpath();
    Init_classifier_ext();
    matrix_class = rb_path2class("Classifier::Linalg::Matrix");
    vector_class = rb_path2class("Classifier::Linalg::Vector");
    ruby_ready = 1;
    return 0;
}

int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
    size_t offset = 0;
    size_t rows;
    size_t cols;
    VALUE matrix;
    VALUE other;
    VALUE vector;
    VALUE transposed;

    if (!ruby_ready || size < 2) {
        return 0;
    }

    rows = (size_t)(data[offset++] % MAX_DIM) + 1;
    cols = (size_t)(data[offset++] % MAX_DIM) + 1;
    matrix = build_matrix(rows, cols, data, size, &offset);
    if (NIL_P(matrix)) {
        return 0;
    }

    transposed = call_protected(matrix, rb_intern("trans"), 0, NULL);
    if (!NIL_P(transposed) && rows == cols) {
        VALUE mul_args[1] = { transposed };
        (void)call_protected(matrix, rb_intern("*"), 1, mul_args);
    }

    other = build_matrix(cols, rows, data, size, &offset);
    if (!NIL_P(other)) {
        VALUE mul_args[1] = { other };
        (void)call_protected(matrix, rb_intern("*"), 1, mul_args);
    }

    if (rows > 0 && rows == cols) {
        (void)call_protected(matrix, rb_intern("SV_decomp"), 0, NULL);
    }

    {
        VALUE vargs[1] = { SIZET2NUM(cols) };
        vector = call_protected(vector_class, rb_intern("alloc"), 1, vargs);
        if (!NIL_P(vector)) {
            size_t i;
            for (i = 0; i < cols; i++) {
                VALUE set_args[2] = { SIZET2NUM(i), DBL2NUM(next_double(data, size, &offset)) };
                (void)call_protected(vector, rb_intern("[]="), 2, set_args);
            }
            (void)call_protected(vector, rb_intern("normalize"), 0, NULL);
            (void)call_protected(vector, rb_intern("sum"), 0, NULL);
            {
                VALUE mul_args[1] = { vector };
                (void)call_protected(matrix, rb_intern("*"), 1, mul_args);
            }
        }
    }

    rb_gc();
    return 0;
}
