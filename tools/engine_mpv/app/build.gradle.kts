import java.io.File
import java.net.URI
import java.security.MessageDigest
import java.util.Properties
import java.util.zip.ZipFile

plugins {
    id("com.android.application")
}

// 凡人 MPV 播放内核引擎包（引擎外置第 1 步）：独立 APK，包名
// com.fanren.engine.mpv，只装一颗 libmpv.so（arm64-v8a）。宿主在
// 运行时经 PackageManager 取本包的 nativeLibraryDir、跨包加载这颗
// so 进宿主进程（DS 同款装载型形态）；libmediakitandroidhelper.so
// 是 JNI 库、跨包无法注册，永远留宿主主体，不进本包。
//
// libmpv 的来源与宿主严格同源：宿主 pubspec 钉的
// media_kit_libs_android_video 1.3.8 在构建期下载
// libmpv-android-video-build v1.1.7 的 default-arm64-v8a.jar
// （内含 libmpv.so＋libmediakitandroidhelper.so，FFmpeg/libass 已
// 静态链进 libmpv，DT_NEEDED 只剩系统库）。本工程下同一份 jar、
// 同一道 MD5 校验，只取其中的 libmpv.so——引擎包与宿主 Dart 层
// （media_kit 1.2.6）永远是同一批比特，不存在版本错位。宿主升级
// media_kit_libs 时必须同步改这里的 LIBMPV_BUILD 钉值并重发引擎包。

val libmpvBuild = "v1.1.7"
val libmpvJarUrl =
    "https://github.com/media-kit/libmpv-android-video-build/releases/download/$libmpvBuild/default-arm64-v8a.jar"
val libmpvJarMd5 = "83df25b61193af8fa815e373143ac9af"

val mpvJarFile = layout.buildDirectory.file("libmpv/default-arm64-v8a.jar")
val mpvJniLibsDir = layout.buildDirectory.dir("generated/mpvJniLibs")

fun md5Hex(file: File): String =
    MessageDigest.getInstance("MD5").digest(file.readBytes())
        .joinToString("") { "%02x".format(it) }

val fetchLibmpv = tasks.register("fetchLibmpv") {
    group = "build"
    description = "Downloads the pinned libmpv-android jar (MD5-verified) and extracts libmpv.so for arm64-v8a."
    inputs.property("url", libmpvJarUrl)
    inputs.property("md5", libmpvJarMd5)
    outputs.file(mpvJarFile)
    outputs.dir(mpvJniLibsDir)
    doLast {
        val jarFile = mpvJarFile.get().asFile
        jarFile.parentFile.mkdirs()
        if (jarFile.isFile && md5Hex(jarFile) != libmpvJarMd5) {
            jarFile.delete()
        }
        if (!jarFile.isFile) {
            println("Downloading libmpv jar from: $libmpvJarUrl")
            jarFile.outputStream().use { out ->
                URI(libmpvJarUrl).toURL().openStream().use { input ->
                    input.copyTo(out)
                }
            }
            val actual = md5Hex(jarFile)
            if (actual != libmpvJarMd5) {
                jarFile.delete()
                throw GradleException("MD5 verification failed for libmpv jar: $actual != $libmpvJarMd5")
            }
        }
        val outFile = File(mpvJniLibsDir.get().asFile, "arm64-v8a/libmpv.so")
        outFile.parentFile.mkdirs()
        ZipFile(jarFile).use { zip ->
            val entry = zip.getEntry("lib/arm64-v8a/libmpv.so")
                ?: throw GradleException("lib/arm64-v8a/libmpv.so missing in $libmpvJarUrl")
            zip.getInputStream(entry).use { input ->
                outFile.outputStream().use { input.copyTo(it) }
            }
        }
        println("Extracted libmpv.so (${outFile.length()} bytes) from $libmpvBuild")
    }
}

tasks.named("preBuild") { dependsOn(fetchLibmpv) }

// 签名与宿主同一把钥：材料只从环境变量进（CI 在构建前把与主包
// 完全相同的四件套写入环境，见 .github/workflows/engine-mpv.yml）。
// 本地无材料时产出未签名包，仅供检查内容，绝不可分发——信任校验
// 以宿主签名者证书为锚，未签名/异签名的引擎包在宿主侧一律判
// 「签名不符」拒绝使用。
val signingProperties = Properties().apply {
    val file = rootProject.file("keystore.properties")
    if (file.isFile) file.inputStream().use { load(it) }
}

fun signingValue(key: String, vararg environmentNames: String): String? =
    signingProperties.getProperty(key)?.takeIf { it.isNotBlank() }
        ?: environmentNames.firstNotNullOfOrNull { name ->
            System.getenv(name)?.takeIf { it.isNotBlank() }
        }

val releaseStoreFile = signingValue("storeFile", "RELEASE_KEYSTORE_FILE")
val releaseStorePassword = signingValue("storePassword", "RELEASE_STORE_PASSWORD")
val releaseKeyAlias = signingValue("keyAlias", "RELEASE_KEY_ALIAS")
val releaseKeyPassword = signingValue("keyPassword", "RELEASE_KEY_PASSWORD")
val hasReleaseSigning = listOf(
    releaseStoreFile,
    releaseStorePassword,
    releaseKeyAlias,
    releaseKeyPassword,
).all { it != null }

android {
    namespace = "com.fanren.engine.mpv"
    compileSdk = 35

    defaultConfig {
        applicationId = "com.fanren.engine.mpv"
        minSdk = 24
        targetSdk = 34
        // 升版纪律（第 0 步定版）：versionName 必须与索引条目的
        // version（即 plugin.json 的 pluginVersion）同步升，版本
        // 协商按 versionName 比对。
        // 1.0.1（2026-12-04）：载荷比特与 1.0.0 逐字不变，只把签名
        // 形态对齐宿主签名轮换（双签＋v3 血统）——1.0.0 是轮换前旧钥
        // 单签，宿主 +6 起在 API 33+ 的现行签名者是新钥，信任校验
        // 单值比对必然判「签名不一致」，引擎包必须随轮换同滚。
        versionCode = 2
        versionName = "1.0.1"
        ndk {
            abiFilters += listOf("arm64-v8a")
        }
    }

    sourceSets {
        getByName("main") {
            // 生成目录是 Provider 实例：AGP 9 默认拒绝，靠
            // gradle.properties 的 android.sourceset.disallowProvider
            // =false 放行（官方错误信息给的口子）；任务依赖不自动
            // 携带，已由 preBuild 显式 dependsOn(fetchLibmpv) 补上。
            jniLibs.srcDirs(mpvJniLibsDir)
        }
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                storeFile = rootProject.file(releaseStoreFile!!)
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
                enableV1Signing = true
                enableV2Signing = true
            }
        }
    }

    buildTypes {
        release {
            if (hasReleaseSigning) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
    }

    packaging {
        jniLibs {
            // 必须解包落盘：宿主按 nativeLibraryDir 的真实文件路径
            // 跨包加载 libmpv.so，APK 内映射形态没有可加载的文件。
            // 清单里另有 android:extractNativeLibs="true" 双保险。
            useLegacyPackaging = true
        }
    }

    lint {
        disable += "ExpiredTargetSdkVersion"
    }
}
