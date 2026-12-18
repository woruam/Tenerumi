import 'dart:io';

bool? debugAudioPlatformAvailableOverride;

bool get nativeAudioAvailable =>
    debugAudioPlatformAvailableOverride ?? Platform.isAndroid;
