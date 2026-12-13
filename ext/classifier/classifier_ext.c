/*
 * classifier_ext.c
 * Main entry point for the Classifier native linear algebra extension
 *
 * This extension provides zero-dependency Vector, Matrix, and SVD
 * implementations for the Classifier gem's LSI functionality.
 */

#include "linalg.h"

VALUE mClassifierLinalg;
VALUE cClassifierVector;
VALUE cClassifierMatrix;

size_t linalg_non_negative_size(VALUE value, const char *negative_message)
{
    VALUE number = RB_FLOAT_TYPE_P(value) ? value : rb_to_int(value);

    if (RTEST(rb_funcall(number, rb_intern("<="), 1, INT2FIX(-1)))) {
        rb_raise(rb_eArgError, "%s", negative_message);
    }
    return NUM2SIZET(number);
}

static VALUE linalg_allocate_zeroed_doubles_body(VALUE count)
{
    double *data = ALLOC_N(double, (size_t)count);
    memset(data, 0, (size_t)count * sizeof(double));
    return (VALUE)data;
}

double *linalg_allocate_zeroed_doubles(size_t count, void *owner)
{
    int state = 0;
    VALUE data = rb_protect(linalg_allocate_zeroed_doubles_body, (VALUE)count, &state);

    if (state) {
        xfree(owner);
        rb_jump_tag(state);
    }
    return (double *)data;
}

void linalg_raise_uninitialized(VALUE obj)
{
    rb_raise(rb_eTypeError, "uninitialized %"PRIsVALUE, rb_obj_class(obj));
}

void Init_classifier_ext(void)
{
    /* Define Classifier::Linalg module */
    VALUE mClassifier = rb_define_module("Classifier");
    mClassifierLinalg = rb_define_module_under(mClassifier, "Linalg");

    /* Initialize Vector and Matrix classes */
    Init_vector();
    Init_matrix();
    Init_svd();
    Init_incremental_svd();
    Init_eigen();
    Init_logistic();
}
