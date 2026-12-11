import java.io.InputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.Key;
import java.security.KeyStore;
import java.security.PrivateKey;
import java.security.cert.Certificate;
import java.security.cert.X509Certificate;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import java.util.Properties;

/** Fail-closed validation for Android release signing material. */
public final class ReleaseSigningValidator {
    private static final List<String> REQUIRED_PROPERTIES = List.of(
            "storeFile", "storePassword", "keyAlias", "keyPassword");

    private ReleaseSigningValidator() {}

    public static void main(String[] args) {
        if (args.length != 2) {
            reject("usage: ReleaseSigningValidator.java <keystore.properties> <android-root>");
        }
        try {
            validate(Path.of(args[0]), Path.of(args[1]));
            System.out.println("release-signing-valid: private-key entry verified");
        } catch (ValidationFailure failure) {
            reject(failure.getMessage());
        }
    }

    private static void validate(Path propertiesPath, Path androidRoot) {
        if (!Files.isRegularFile(propertiesPath)) {
            throw new ValidationFailure("keystore.properties is missing");
        }

        Properties properties = new Properties();
        try (InputStream input = Files.newInputStream(propertiesPath)) {
            properties.load(input);
        } catch (Exception error) {
            throw new ValidationFailure("keystore.properties could not be read");
        }

        List<String> missing = new ArrayList<>();
        for (String name : REQUIRED_PROPERTIES) {
            if (value(properties, name).isBlank()) missing.add(name);
        }
        if (!missing.isEmpty()) {
            throw new ValidationFailure("missing signing properties: " + String.join(", ", missing));
        }

        Path configuredPath;
        try {
            configuredPath = Path.of(value(properties, "storeFile"));
        } catch (Exception error) {
            throw new ValidationFailure("storeFile is not a valid path");
        }
        Path storePath = configuredPath.isAbsolute()
                ? configuredPath.normalize()
                : androidRoot.resolve(configuredPath).normalize();
        String fileName = storePath.getFileName() == null
                ? ""
                : storePath.getFileName().toString().toLowerCase(Locale.ROOT);
        String alias = value(properties, "keyAlias");
        if (fileName.equals("debug.keystore") || alias.equalsIgnoreCase("androiddebugkey")) {
            throw new ValidationFailure("debug signing identities are forbidden for release");
        }
        if (!Files.isRegularFile(storePath)) {
            throw new ValidationFailure("configured release keystore does not exist");
        }

        char[] storePassword = value(properties, "storePassword").toCharArray();
        char[] keyPassword = value(properties, "keyPassword").toCharArray();
        KeyStore store = loadStore(storePath, storePassword);
        try {
            if (!store.containsAlias(alias) || !store.isKeyEntry(alias)) {
                throw new ValidationFailure("configured keyAlias is not a private-key entry");
            }
            Key key = store.getKey(alias, keyPassword);
            Certificate certificate = store.getCertificate(alias);
            if (!(key instanceof PrivateKey) || certificate == null) {
                throw new ValidationFailure("configured keyAlias is not a complete signing identity");
            }
            if (isStandardAndroidDebugCertificate(certificate)) {
                throw new ValidationFailure(
                        "standard Android debug certificates are forbidden for release");
            }
        } catch (ValidationFailure failure) {
            throw failure;
        } catch (Exception error) {
            throw new ValidationFailure("release key password or private-key entry is invalid");
        }
    }

    private static KeyStore loadStore(Path storePath, char[] password) {
        for (String type : List.of("JKS", "PKCS12")) {
            try (InputStream input = Files.newInputStream(storePath)) {
                KeyStore store = KeyStore.getInstance(type);
                store.load(input, password);
                return store;
            } catch (Exception ignored) {
                // Try the other standard Android signing-store format without exposing key details.
            }
        }
        throw new ValidationFailure("release keystore format or storePassword is invalid");
    }

    private static String value(Properties properties, String name) {
        String value = properties.getProperty(name);
        // Preserve passwords and aliases byte-for-byte as Gradle does. Blankness is checked separately.
        return value == null ? "" : value;
    }

    private static boolean isStandardAndroidDebugCertificate(Certificate certificate) {
        if (!(certificate instanceof X509Certificate x509)) return false;
        String subject = x509.getSubjectX500Principal().getName().toLowerCase(Locale.ROOT);
        return subject.contains("cn=android debug") && subject.contains("o=android");
    }

    private static void reject(String message) {
        System.err.println("error: Android release signing rejected: " + message);
        System.exit(2);
    }

    private static final class ValidationFailure extends RuntimeException {
        ValidationFailure(String message) {
            super(message);
        }
    }
}
