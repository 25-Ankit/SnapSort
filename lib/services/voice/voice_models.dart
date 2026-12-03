/// A speech-recognition locale that can be selected in Settings.
class VoiceLocale {
  const VoiceLocale(this.id, this.name);

  final String id;
  final String name;

  @override
  bool operator ==(Object other) =>
      identical(this, other) || other is VoiceLocale && other.id == id;

  @override
  int get hashCode => id.hashCode;

  @override
  String toString() => 'VoiceLocale($id, $name)';
}
