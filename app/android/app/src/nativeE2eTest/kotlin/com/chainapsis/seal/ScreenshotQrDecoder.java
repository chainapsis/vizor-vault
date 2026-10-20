package com.chainapsis.seal;

import com.google.zxing.BinaryBitmap;
import com.google.zxing.RGBLuminanceSource;
import com.google.zxing.Result;
import com.google.zxing.ResultPoint;
import com.google.zxing.common.HybridBinarizer;
import com.google.zxing.multi.qrcode.QRCodeMultiReader;

/** Normal detection of observed screenshot pixels, independent of expected native matrices. */
final class ScreenshotQrDecoder {
    static final class Attempt {
        final String text;
        final Throwable failure;
        final String operation;

        Attempt(String text, Throwable failure, String operation) {
            this.text = text;
            this.failure = failure;
            this.operation = operation;
        }

        String valueOrThrow() throws Throwable {
            if (failure != null) throw failure;
            return text;
        }
    }

    static Attempt decode(int[] pixels, int width, int height) {
        QRCodeMultiReader reader = null;
        String operation = "RGBLuminanceSource";
        try {
            RGBLuminanceSource source = new RGBLuminanceSource(width, height, pixels);
            operation = "QRCodeMultiReader";
            reader = new QRCodeMultiReader();
            operation = "HybridBinarizer";
            HybridBinarizer binarizer = new HybridBinarizer(source);
            operation = "BinaryBitmap";
            BinaryBitmap bitmap = new BinaryBitmap(binarizer);
            operation = "QRCodeMultiReader.decodeMultiple";
            // A payload can contain a false finder pattern. Enumerate ordinary
            // detector candidates, then require one independently decoded QR.
            Result[] candidates = reader.decodeMultiple(bitmap);
            operation = "single observed QR";
            if (candidates.length != 1) {
                throw new IllegalStateException("Exactly one observed QR required");
            }
            operation = "observed QR geometry";
            ResultPoint[] points = candidates[0].getResultPoints();
            // Structured-append concatenation has no observed code geometry.
            if (points == null || points.length < 3) {
                throw new IllegalStateException("Observed QR geometry required");
            }
            for (ResultPoint point : points) {
                if (!Float.isFinite(point.getX()) || !Float.isFinite(point.getY()) ||
                        point.getX() < 0 || point.getX() >= width ||
                        point.getY() < 0 || point.getY() >= height) {
                    throw new IllegalStateException("QR geometry outside screenshot crop");
                }
            }
            operation = "decoded text";
            return new Attempt(candidates[0].getText(), null, operation);
        } catch (Throwable failure) {
            return new Attempt(null, failure, operation);
        } finally {
            if (reader != null) reader.reset();
        }
    }

    private ScreenshotQrDecoder() {}
}
