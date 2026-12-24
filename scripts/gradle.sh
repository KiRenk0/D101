# 运行 Gradle：bash scripts/gradle.sh <任务...>
# 需要 JDK 21（AICOC_JDK 或 JAVA_HOME）和 Android SDK（.tools/android-sdk 或 ANDROID_HOME）
R=$(cygpath -m "$(cd "$(dirname "$0")/.." && pwd)")
source "$R/scripts/env.sh"
export JAVA_HOME="${AICOC_JDK:-$JAVA_HOME}"
[ -d "$R/.tools/android-sdk" ] && export ANDROID_HOME="$R/.tools/android-sdk"
export ANDROID_SDK_ROOT="$ANDROID_HOME"
[ -n "$JAVA_HOME" ] || { echo "请先用 AICOC_JDK 或 JAVA_HOME 指明 JDK 21 的位置"; exit 1; }
cd "$R/android" && exec "$JAVA_HOME/bin/java" -Djava.io.tmpdir="$R/.tools/tmp" -classpath gradle/wrapper/gradle-wrapper.jar org.gradle.wrapper.GradleWrapperMain --console=plain "$@"
