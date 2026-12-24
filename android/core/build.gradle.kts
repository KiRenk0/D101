import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    id("org.jetbrains.kotlin.jvm")
    id("org.jetbrains.kotlin.plugin.serialization")
}

java {
    sourceCompatibility = JavaVersion.VERSION_1_8
    targetCompatibility = JavaVersion.VERSION_1_8
}
kotlin {
    compilerOptions {
        jvmTarget = JvmTarget.JVM_1_8
        // 只允许使用 Java 8 接口，避免误用旧手机上没有的方法
        freeCompilerArgs.add("-Xjdk-release=1.8")
        optIn.addAll("kotlinx.serialization.ExperimentalSerializationApi")
    }
}

// 模拟的 LLM 和内存数据库，核心与界面的测试共用
kotlin.sourceSets["test"].kotlin.srcDir("src/mock/kotlin")

dependencies {
    api("org.jetbrains.kotlinx:kotlinx-serialization-json:1.13.0")
    api("org.jetbrains.kotlinx:kotlinx-coroutines-core:1.11.0")
    api("com.squareup.okhttp3:okhttp:5.5.1")
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.jetbrains.kotlinx:kotlinx-coroutines-test:1.11.0")
    testImplementation("org.xerial:sqlite-jdbc:3.55.0.0")
}

// 与 Windows 端共用的规则数据
tasks.processResources { from("../../shared/data") { into("aicoc") } }
tasks.test {
    systemProperty("spec.dir", rootDir.resolve("../shared/spec").canonicalPath)
    systemProperty("file.encoding", "UTF-8")
    inputs.dir("../../shared/spec")
    testLogging {
        events("failed")
        exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL
    }
}
