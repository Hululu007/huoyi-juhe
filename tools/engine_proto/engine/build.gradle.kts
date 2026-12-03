plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("com.chaquo.python")
}

android {
    namespace = "com.fanren.engineproto"
    compileSdk = 35

    defaultConfig {
        applicationId = "com.fanren.engineproto.pyengine"
        minSdk = 24
        targetSdk = 28
        versionCode = 1
        versionName = "0.1.0"
        ndk {
            // 原型跑 x86_64 模拟器；生产目标 ABI 为 arm64-v8a（报告注明）
            abiFilters += listOf("x86_64")
        }
    }

    buildFeatures {
        aidl = true
    }

    lint {
        disable += "ExpiredTargetSdkVersion"
    }

    packaging {
        jniLibs {
            useLegacyPackaging = true
        }
    }
}

chaquopy {
    defaultConfig {
        version = "3.12"
        buildPython("/usr/bin/python3")
        // 原型蜘蛛 baofengzy 纯标准库（requests 缺失自动回退 urllib），
        // pip 集留空以隔离变量；生产引擎需带凡人同款 pip 集（报告注明）。
    }
}

dependencies {
    implementation("org.jetbrains.kotlin:kotlin-stdlib:2.2.20")
}
