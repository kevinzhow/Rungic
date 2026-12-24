// The native half of Spake2Context.kt: BoringSSL's SPAKE2 (openssl/curve25519.h), one context per
// pairing attempt. adbd pairs with the same functions (system/core/adb/pairing_auth).
#include <jni.h>
#include <stdint.h>
#include <openssl/curve25519.h>

#define FN(name) Java_io_github_muntashirakon_crypto_spake2_Spake2Context_##name

JNIEXPORT jlong JNICALL FN(nativeNew)(JNIEnv *env, jclass clazz, jboolean alice, jbyteArray myName, jbyteArray theirName) {
    jsize myLength = (*env)->GetArrayLength(env, myName);
    jsize theirLength = (*env)->GetArrayLength(env, theirName);
    jbyte *my = (*env)->GetByteArrayElements(env, myName, NULL);
    jbyte *their = (*env)->GetByteArrayElements(env, theirName, NULL);
    SPAKE2_CTX *ctx = NULL;
    if (my != NULL && their != NULL) {
        ctx = SPAKE2_CTX_new(alice ? spake2_role_alice : spake2_role_bob,
                             (const uint8_t *) my, (size_t) myLength, (const uint8_t *) their, (size_t) theirLength);
    }
    if (my != NULL) (*env)->ReleaseByteArrayElements(env, myName, my, JNI_ABORT);
    if (their != NULL) (*env)->ReleaseByteArrayElements(env, theirName, their, JNI_ABORT);
    return (jlong) (intptr_t) ctx;
}

static jbyteArray bytes(JNIEnv *env, const uint8_t *data, size_t length) {
    jbyteArray array = (*env)->NewByteArray(env, (jsize) length);
    if (array != NULL) (*env)->SetByteArrayRegion(env, array, 0, (jsize) length, (const jbyte *) data);
    return array;
}

/** Our message for [password]; null when BoringSSL refuses. */
JNIEXPORT jbyteArray JNICALL FN(nativeGenerateMessage)(JNIEnv *env, jclass clazz, jlong handle, jbyteArray password) {
    uint8_t message[SPAKE2_MAX_MSG_SIZE];
    size_t length = 0;
    jsize passwordLength = (*env)->GetArrayLength(env, password);
    jbyte *secret = (*env)->GetByteArrayElements(env, password, NULL);
    if (secret == NULL) return NULL;
    int ok = SPAKE2_generate_msg((SPAKE2_CTX *) (intptr_t) handle, message, &length, sizeof(message),
                                 (const uint8_t *) secret, (size_t) passwordLength);
    (*env)->ReleaseByteArrayElements(env, password, secret, JNI_ABORT);
    return ok == 1 ? bytes(env, message, length) : NULL;
}

/** The shared key from their message; null when it does not check out. */
JNIEXPORT jbyteArray JNICALL FN(nativeProcessMessage)(JNIEnv *env, jclass clazz, jlong handle, jbyteArray theirMessage) {
    uint8_t key[SPAKE2_MAX_KEY_SIZE];
    size_t length = 0;
    jsize messageLength = (*env)->GetArrayLength(env, theirMessage);
    jbyte *message = (*env)->GetByteArrayElements(env, theirMessage, NULL);
    if (message == NULL) return NULL;
    int ok = SPAKE2_process_msg((SPAKE2_CTX *) (intptr_t) handle, key, &length, sizeof(key),
                                (const uint8_t *) message, (size_t) messageLength);
    (*env)->ReleaseByteArrayElements(env, theirMessage, message, JNI_ABORT);
    return ok == 1 ? bytes(env, key, length) : NULL;
}

JNIEXPORT void JNICALL FN(nativeFree)(JNIEnv *env, jclass clazz, jlong handle) {
    SPAKE2_CTX_free((SPAKE2_CTX *) (intptr_t) handle);
}
