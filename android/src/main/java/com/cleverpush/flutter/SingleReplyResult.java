package com.cleverpush.flutter;

import android.util.Log;

import java.util.concurrent.atomic.AtomicBoolean;

import io.flutter.plugin.common.MethodChannel;

/**
 * Forwards only the first reply to the wrapped result. Flutter throws an
 * IllegalStateException ("Reply already submitted") on any further reply.
 */
class SingleReplyResult implements MethodChannel.Result {
    private final MethodChannel.Result delegate;
    private final String method;
    private final AtomicBoolean replied = new AtomicBoolean(false);

    SingleReplyResult(MethodChannel.Result delegate, String method) {
        this.delegate = delegate;
        this.method = method;
    }

    @Override
    public void success(Object result) {
        if (claimReply()) {
            delegate.success(result);
        }
    }

    @Override
    public void error(String errorCode, String errorMessage, Object errorDetails) {
        if (claimReply()) {
            delegate.error(errorCode, errorMessage, errorDetails);
        }
    }

    @Override
    public void notImplemented() {
        if (claimReply()) {
            delegate.notImplemented();
        }
    }

    private boolean claimReply() {
        if (replied.compareAndSet(false, true)) {
            return true;
        }
        Log.d("CleverPush", "Ignoring duplicate reply for " + method);
        return false;
    }
}
