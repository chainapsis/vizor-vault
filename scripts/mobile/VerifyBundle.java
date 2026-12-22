import java.io.OutputStream;
import java.security.MessageDigest;
import java.util.HashSet;
import java.util.HexFormat;
import java.util.jar.JarFile;

// Verify the uploaded AAB itself. The APK generated for inspection is re-signed.
class VerifyBundle {
    public static void main(String[] args) throws Exception {
        var names = new HashSet<String>();
        var sha256 = MessageDigest.getInstance("SHA-256");
        try (var jar = new JarFile(args[0], true)) {
            for (var entries = jar.entries(); entries.hasMoreElements();) {
                var entry = entries.nextElement();
                String name = entry.getName();
                if (!names.add(name)) throw new SecurityException("Duplicate JAR entry");
                if (entry.isDirectory() || name.matches("META-INF/(MANIFEST[.]MF|[^/]+[.](SF|RSA|DSA|EC))")) continue;
                try (var stream = jar.getInputStream(entry)) {
                    stream.transferTo(OutputStream.nullOutputStream());
                }
                var signers = entry.getCodeSigners();
                if (signers == null || signers.length != 1) throw new SecurityException("Missing or multiple AAB signers");
                var leaf = signers[0].getSignerCertPath().getCertificates().get(0);
                if (!HexFormat.of().formatHex(sha256.digest(leaf.getEncoded())).equalsIgnoreCase(args[1])) {
                    throw new SecurityException("Unexpected AAB signer");
                }
            }
        }
        if (!names.contains("base/manifest/AndroidManifest.xml")) throw new SecurityException("No base module");
    }
}
