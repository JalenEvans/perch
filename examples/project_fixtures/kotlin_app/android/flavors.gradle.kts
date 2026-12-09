
android {
    flavorDimensions += "env"
    productFlavors {
        create("dev") {
            dimension = "env"
            applicationIdSuffix = ".dev"
            manifestPlaceholders["appAuthRedirectScheme"] = "com.example.fixture.dev"
        }
        create("prod") {
            dimension = "env"
            manifestPlaceholders["appAuthRedirectScheme"] = "com.example.fixture"
        }
    }
}
