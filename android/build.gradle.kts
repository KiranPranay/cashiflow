allprojects {
    repositories {
        google()
        mavenCentral()
        // Tara Core's client SDK is not on a public repo. Publish it with:
        //   cd ~/projects/taracore && ./gradlew :api:publishToMavenLocal \
        //       :client-sdk:publishToMavenLocal
        mavenLocal()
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
