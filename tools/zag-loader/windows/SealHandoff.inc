// Compiled into the Windows private helper. Return the CryptoKit combined
// representation: a 12-byte nonce, ciphertext, then a 16-byte GCM tag.
void SealHandoff(const fs::path& requestPath, bool pairing)
{
    const auto request = ReadFile(requestPath, pairing ? 65536 : 16384);
    constexpr size_t maximum = 65536;
    struct SecretInput {
        std::array<unsigned char, maximum + 33> data{};
        ~SecretInput() { OPENSSL_cleanse(data.data(), data.size()); }
    } input;
#ifdef _WIN32
    Require(_setmode(_fileno(stdin), _O_BINARY) != -1);
    Require(_setmode(_fileno(stdout), _O_BINARY) != -1);
#endif
    const auto length = std::fread(input.data.data(), 1, input.data.size(), stdin);
    Require(!std::ferror(stdin) && length > 32 && length <= maximum + 32);
    const int payloadSize = static_cast<int>(length - 32);
    const char* info = pairing ? "Zag Store pairing handoff v1" : "Zag Store signing identity handoff v1";

    using Key = std::unique_ptr<EVP_PKEY, decltype(&EVP_PKEY_free)>;
    using Context = std::unique_ptr<EVP_PKEY_CTX, decltype(&EVP_PKEY_CTX_free)>;
    Key peer(EVP_PKEY_new_raw_public_key(EVP_PKEY_X25519, nullptr, input.data.data(), 32), EVP_PKEY_free);
    Key sender(EVP_PKEY_Q_keygen(nullptr, nullptr, "X25519"), EVP_PKEY_free);
    Require(peer && sender);
    Context agree(EVP_PKEY_CTX_new(sender.get(), nullptr), EVP_PKEY_CTX_free);
    Require(agree && EVP_PKEY_derive_init(agree.get()) == 1 && EVP_PKEY_derive_set_peer(agree.get(), peer.get()) == 1);
    struct SessionSecrets {
        std::array<unsigned char, 32> shared{}, key{};
        ~SessionSecrets() {
            OPENSSL_cleanse(shared.data(), shared.size());
            OPENSSL_cleanse(key.data(), key.size());
        }
    } secret;
    size_t size = secret.shared.size();
    Require(EVP_PKEY_derive(agree.get(), secret.shared.data(), &size) == 1 && size == secret.shared.size());

    std::array<unsigned char, 32> salt{}, publicKey{};
    unsigned int digestSize = 0;
    Require(EVP_Digest(request.data(), request.size(), salt.data(), &digestSize, EVP_sha256(), nullptr) == 1 &&
            digestSize == salt.size());
    Context hkdf(EVP_PKEY_CTX_new_id(EVP_PKEY_HKDF, nullptr), EVP_PKEY_CTX_free);
    size = secret.key.size();
    Require(hkdf && EVP_PKEY_derive_init(hkdf.get()) == 1 &&
            EVP_PKEY_CTX_set_hkdf_md(hkdf.get(), EVP_sha256()) == 1 &&
            EVP_PKEY_CTX_set1_hkdf_salt(hkdf.get(), salt.data(), static_cast<int>(salt.size())) == 1 &&
            EVP_PKEY_CTX_set1_hkdf_key(hkdf.get(), secret.shared.data(), static_cast<int>(secret.shared.size())) == 1 &&
            EVP_PKEY_CTX_add1_hkdf_info(hkdf.get(), reinterpret_cast<const unsigned char*>(info),
                                       static_cast<int>(std::strlen(info))) == 1 &&
            EVP_PKEY_derive(hkdf.get(), secret.key.data(), &size) == 1 && size == secret.key.size());
    size = publicKey.size();
    Require(EVP_PKEY_get_raw_public_key(sender.get(), publicKey.data(), &size) == 1 && size == publicKey.size());

    constexpr int nonceSize = 12;
    constexpr int tagSize = 16;
    vector<unsigned char> box(nonceSize + payloadSize + tagSize);
    std::unique_ptr<EVP_CIPHER_CTX, decltype(&EVP_CIPHER_CTX_free)> cipher(EVP_CIPHER_CTX_new(), EVP_CIPHER_CTX_free);
    Require(cipher && RAND_bytes(box.data(), nonceSize) == 1 &&
            EVP_EncryptInit_ex(cipher.get(), EVP_aes_256_gcm(), nullptr, secret.key.data(), box.data()) == 1);
    int written = 0, tail = 0;
    Require(EVP_EncryptUpdate(cipher.get(), nullptr, &written,
                              reinterpret_cast<const unsigned char*>(request.data()),
                              static_cast<int>(request.size())) == 1 &&
            EVP_EncryptUpdate(cipher.get(), box.data() + nonceSize, &written, input.data.data() + 32, payloadSize) == 1 &&
            written == payloadSize &&
            EVP_EncryptFinal_ex(cipher.get(), box.data() + nonceSize + written, &tail) == 1 && tail == 0 &&
            EVP_CIPHER_CTX_ctrl(cipher.get(), EVP_CTRL_GCM_GET_TAG, tagSize, box.data() + nonceSize + payloadSize) == 1);
    Require(std::fwrite(publicKey.data(), 1, publicKey.size(), stdout) == publicKey.size() &&
            std::fwrite(box.data(), 1, box.size(), stdout) == box.size());
}
