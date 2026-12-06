/*
 * logistic.c
 * Native training epoch for Classifier::LogisticRegression
 *
 * The pure Ruby trainer in lib/classifier/logistic_regression.rb runs the
 * same arithmetic in the same order. Floating point here must stay strict
 * (no reassociation, no fused multiply-add) so both backends produce the
 * same weights, so fast-math is switched off for this file.
 */

#if defined(__clang__)
#pragma float_control(precise, on)
#pragma clang fp contract(off)
#elif defined(__GNUC__)
#pragma GCC optimize("no-fast-math", "fp-contract=off")
#endif

#include "linalg.h"

/* Same summation as Ruby's Array#sum for finite Floats (Kahan-Babuska). */
static double kahan_babuska_sum(const double *values, size_t count)
{
    double sum = 0.0;
    double compensation = 0.0;

    for (size_t i = 0; i < count; i++) {
        double x = values[i];
        double t = sum + x;
        if (fabs(sum) >= fabs(x)) {
            compensation += ((sum - t) + x);
        } else {
            compensation += ((x - t) + sum);
        }
        sum = t;
    }
    return sum + compensation;
}

static long fetch_index(VALUE ary, long i, long limit, const char *name)
{
    long value = NUM2LONG(rb_ary_entry(ary, i));
    if (value < 0 || value >= limit) {
        rb_raise(rb_eArgError, "%s out of range: %ld", name, value);
    }
    return value;
}

/*
 * call-seq:
 *   weights.softmax_sgd_epoch(bias, offsets, indices, values, labels, order,
 *                             learning_rate, regularization) -> Float
 *
 * Runs one epoch of per-sample SGD for multinomial logistic regression.
 * +self+ is the categories x words weight matrix and +bias+ a 1 x categories
 * matrix; both are updated in place. Sample +s+ owns entries
 * offsets[s]...offsets[s + 1] of +indices+ (word columns) and +values+
 * (feature values) and has category row labels[s]. Samples are visited in
 * the order given by +order+. Returns the summed cross-entropy loss plus
 * the L2 penalty of the updated weights.
 */
static VALUE rb_cmatrix_softmax_sgd_epoch(VALUE self, VALUE rb_bias, VALUE rb_offsets,
                                          VALUE rb_indices, VALUE rb_values, VALUE rb_labels,
                                          VALUE rb_order, VALUE rb_learning_rate,
                                          VALUE rb_regularization)
{
    CMatrix *weights;
    CMatrix *bias;
    GET_CMATRIX(self, weights);
    if (!rb_typeddata_is_kind_of(rb_bias, &cmatrix_type)) {
        rb_raise(rb_eTypeError, "bias must be a Classifier::Linalg::Matrix");
    }
    GET_CMATRIX(rb_bias, bias);

    Check_Type(rb_offsets, T_ARRAY);
    Check_Type(rb_indices, T_ARRAY);
    Check_Type(rb_values, T_ARRAY);
    Check_Type(rb_labels, T_ARRAY);
    Check_Type(rb_order, T_ARRAY);

    long categories = (long)weights->rows;
    long words = (long)weights->cols;
    long samples = RARRAY_LEN(rb_labels);
    long entries = RARRAY_LEN(rb_indices);
    double learning_rate = NUM2DBL(rb_learning_rate);
    double regularization = NUM2DBL(rb_regularization);

    if (categories < 1) rb_raise(rb_eArgError, "weights need at least one category");
    if (bias->rows * bias->cols != (size_t)categories) {
        rb_raise(rb_eArgError, "bias size must match the category count");
    }
    if (RARRAY_LEN(rb_offsets) != samples + 1) {
        rb_raise(rb_eArgError, "offsets must have one entry more than labels");
    }
    if (RARRAY_LEN(rb_values) != entries) {
        rb_raise(rb_eArgError, "indices and values must have the same length");
    }
    if (RARRAY_LEN(rb_order) != samples) {
        rb_raise(rb_eArgError, "order must have one entry per sample");
    }

    /*
     * Copy and check every input before touching the weights. If a check
     * raises, Ruby's GC frees the ALLOCV buffer, as it does after any raise.
     */
    VALUE buffers = 0;
    size_t long_count = (size_t)(samples + 1) + (size_t)entries + 2 * (size_t)samples;
    size_t double_count = (size_t)entries + 2 * (size_t)categories;
    /* Doubles first, so they stay aligned whatever the size of long. */
    char *memory = ALLOCV(buffers, double_count * sizeof(double) + long_count * sizeof(long));
    double *values = (double *)memory;
    double *scores = values + entries;
    double *exps = scores + categories;
    long *offsets = (long *)(exps + categories);
    long *indices = offsets + samples + 1;
    long *labels = indices + entries;
    long *order = labels + samples;

    for (long i = 0; i <= samples; i++) {
        offsets[i] = fetch_index(rb_offsets, i, entries + 1, "offset");
        if (i > 0 && offsets[i] < offsets[i - 1]) {
            ALLOCV_END(buffers);
            rb_raise(rb_eArgError, "offsets must not decrease");
        }
    }
    if (offsets[0] != 0 || offsets[samples] != entries) {
        ALLOCV_END(buffers);
        rb_raise(rb_eArgError, "offsets must start at 0 and end at the entry count");
    }
    for (long i = 0; i < entries; i++) {
        indices[i] = fetch_index(rb_indices, i, words, "word index");
        values[i] = NUM2DBL(rb_ary_entry(rb_values, i));
    }
    for (long i = 0; i < samples; i++) {
        labels[i] = fetch_index(rb_labels, i, categories, "label");
        order[i] = fetch_index(rb_order, i, samples, "sample index");
    }

    double total_loss = 0.0;
    for (long n = 0; n < samples; n++) {
        long s = order[n];
        long start = offsets[s];
        long stop = offsets[s + 1];

        for (long c = 0; c < categories; c++) {
            const double *row = weights->data + c * words;
            double score = bias->data[c];
            for (long e = start; e < stop; e++) {
                score += row[indices[e]] * values[e];
            }
            scores[c] = score;
        }

        double max_score = scores[0];
        for (long c = 1; c < categories; c++) {
            if (scores[c] > max_score) max_score = scores[c];
        }
        for (long c = 0; c < categories; c++) {
            exps[c] = exp(scores[c] - max_score);
        }
        double sum = kahan_babuska_sum(exps, (size_t)categories);

        double target_probability = exps[labels[s]] / sum;
        total_loss -= log(target_probability > 1e-15 ? target_probability : 1e-15);

        for (long c = 0; c < categories; c++) {
            double error = (exps[c] / sum) - (c == labels[s] ? 1.0 : 0.0);
            double *row = weights->data + c * words;
            bias->data[c] -= learning_rate * error;
            for (long e = start; e < stop; e++) {
                long word = indices[e];
                row[word] -= learning_rate * ((error * values[e]) + (regularization * row[word]));
            }
        }
    }
    ALLOCV_END(buffers);

    double penalty = 0.0;
    size_t weight_count = weights->rows * weights->cols;
    for (size_t i = 0; i < weight_count; i++) {
        penalty += 0.5 * regularization * weights->data[i] * weights->data[i];
    }
    return DBL2NUM(total_loss + penalty);
}

void Init_logistic(void)
{
    rb_define_method(cClassifierMatrix, "softmax_sgd_epoch", rb_cmatrix_softmax_sgd_epoch, 8);
}
