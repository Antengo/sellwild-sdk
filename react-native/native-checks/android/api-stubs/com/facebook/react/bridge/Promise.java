package com.facebook.react.bridge;

import org.jetbrains.annotations.Nullable;

public interface Promise {
    void resolve(@Nullable Object value);
}
