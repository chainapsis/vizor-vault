package com.chainapsis.seal

import android.content.res.Resources
import java.util.Locale

/** Formats public presentation values with the ASCII-digit behavior used before resource extraction. */
internal fun Resources.nativeFormat(resourceId: Int, vararg arguments: Any): String =
    String.format(Locale.ROOT, getString(resourceId), *arguments)
