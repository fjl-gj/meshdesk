import java.io.File
import java.util.Properties

plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
}

val signingProps = Properties().apply {
    val home = System.getProperty("user.home")
    val localFile = File(home, ".meshdesk/signing.properties")
    if (localFile.exists()) {
        localFile.inputStream().use { load(it) }
    }
}

val ksFilePath: String? = System.getenv("MESHDESK_KEYSTORE_FILE")
    ?: signingProps.getProperty("storeFile")
val ksStorePass: String? = System.getenv("MESHDESK_STORE_PASS")
    ?: signingProps.getProperty("storePassword")
val ksKeyAlias: String? = System.getenv("MESHDESK_KEY_ALIAS")
    ?: signingProps.getProperty("keyAlias")
val ksKeyPass: String? = System.getenv("MESHDESK_KEY_PASS")
    ?: signingProps.getProperty("keyPassword")
val hasReleaseSigning = !ksFilePath.isNullOrBlank() &&
    File(ksFilePath).exists() &&
    !ksStorePass.isNullOrBlank() &&
    !ksKeyAlias.isNullOrBlank() &&
    !ksKeyPass.isNullOrBlank()

if (System.getenv("MESHDESK_REQUIRE_RELEASE_SIGNING") == "true" && !hasReleaseSigning) {
    throw GradleException("Release signing is required. Check the keystore and signing configuration.")
}

android {
    namespace = "com.meshdesk.app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.meshdesk.app"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                storeFile = File(ksFilePath!!)
                storePassword = ksStorePass
                keyAlias = ksKeyAlias
                keyPassword = ksKeyPass
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (hasReleaseSigning) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
