plugins {
    id("com.android.application")
}

android {
    namespace = "com.fanren.engineproto.host"
    compileSdk = 35

    defaultConfig {
        applicationId = "com.fanren.engineproto.host"
        minSdk = 24
        targetSdk = 35
        versionCode = 1
        versionName = "0.1.0"
    }

    buildFeatures {
        aidl = true
    }
}

dependencies {
    implementation("org.jetbrains.kotlin:kotlin-stdlib:2.2.20")
    implementation("org.json:json:20240303")
}
