allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
subprojects {
    project.evaluationDependsOn(":app")
}

// Force every Android plugin subproject to compile against API 36. Some bundled
// plugins (e.g. file_picker) still declare compileSdk 34, but a transitive
// dependency (flutter_plugin_android_lifecycle 2.x) now requires everything that
// depends on it to compile against 36+. Without this, :file_picker fails
// CheckAarMetadata regardless of the app's own compileSdk.
//
// Set reflectively (find setCompileSdk on the `android` extension) so it stays
// independent of the AGP DSL extension types/version. Runs in afterEvaluate so
// the plugin has already created its android {} block.
subprojects {
    val proj = this
    fun forceCompileSdk36() {
        val android = proj.extensions.findByName("android") ?: return
        runCatching {
            android.javaClass.methods
                .firstOrNull { it.name == "setCompileSdk" && it.parameterTypes.size == 1 }
                ?.invoke(android, 36)
        }
    }
    // evaluationDependsOn(":app") above can leave some subprojects already
    // evaluated by the time this runs — afterEvaluate would throw on those, so
    // configure them in place and defer the rest.
    if (proj.state.executed) forceCompileSdk36() else proj.afterEvaluate { forceCompileSdk36() }
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
