# Keep ML Kit text-recognition classes; R8 must not strip models or APIs.
-keep class com.google.mlkit.** { *; }

# ML Kit ships optional language scripts we do not use. Silence missing-class
# warnings so R8 does not fail on unused text-recognition modules.
-dontwarn com.google.mlkit.vision.text.chinese.**
-dontwarn com.google.mlkit.vision.text.devanagari.**
-dontwarn com.google.mlkit.vision.text.japanese.**
-dontwarn com.google.mlkit.vision.text.korean.**
