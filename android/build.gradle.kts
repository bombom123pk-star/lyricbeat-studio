val googleMavenMirror = uri("https://maven-central.storage-download.googleapis.com/maven2/")

allprojects {
    buildscript.repositories.all {
        if (this is MavenArtifactRepository) {
            val u = url.toString()
            if (u.startsWith("https://repo.maven.apache.org/maven2") || u.startsWith("https://repo1.maven.org/maven2")) {
                url = googleMavenMirror
            }
        }
    }
    repositories.all {
        if (this is MavenArtifactRepository) {
            val u = url.toString()
            if (u.startsWith("https://repo.maven.apache.org/maven2") || u.startsWith("https://repo1.maven.org/maven2")) {
                url = googleMavenMirror
            }
        }
    }
    repositories {
        maven { url = googleMavenMirror }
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

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
