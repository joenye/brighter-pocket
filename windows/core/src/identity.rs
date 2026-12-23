//! Gives Pocket the signing identity it signs the game with, as the Mac's
//! tools/give_signing_identity.sh does: iOS runs only signed code, and Pocket signs a copy of
//! the game's code itself, for each game update too (launcher/Pocket/PocketLocalSigning.m). The
//! key goes over the cable as a PKCS#12 file into the app's Documents; its passphrase is in the
//! installed app's Info.plist (bundle.rs), so neither says anything alone. The app moves it to
//! its keychain and deletes the files at its next start.

use apple_codesign_quick::ProvisioningProfile;
use idevice::afc::{AfcClient, opcode::AfcFopenMode};
use idevice::house_arrest::HouseArrestClient;
use idevice::{IdeviceService, provider::IdeviceProvider};
use isideload::dev::certificates::CertificatesApi;
use isideload::sideload::cert_identity::CertificateIdentity;
use isideload::util::storage::SideloadingStorage;
use p12_keystore::{EncryptionAlgorithm, KeyStore, KeyStoreEntry, MacAlgorithm, PrivateKeyChain};
use rootcause::prelude::*;
use rsa::pkcs1::EncodeRsaPublicKey;
use rsa::pkcs8::{DecodePrivateKey, EncodePrivateKey};
use rsa::{RsaPrivateKey, traits::PublicKeyParts};
use sha2::{Digest, Sha256};
use x509_cert::Certificate;
use x509_cert::der::{Decode, Encode, EncodePem, pem::LineEnding};

use crate::account::{Session, storage};

const FOLDER: &str = "/Documents/LocalSigning";

/// The certificate Apple gave this companion for this account's team, with its key. None: it has
/// none yet, or it is gone. Never a new one: that is for the signing to ask for, and only when
/// Apple has said there is none (isideload asks for one after a failed answer too, and Apple lets
/// a free account have very few).
pub(crate) async fn ours(session: &mut Session) -> Result<Option<CertificateIdentity>, Report> {
    let Some(key) = kept_key(storage().as_ref(), &session.email)? else { return Ok(None) };
    let public = key.to_public_key().to_pkcs1_der()?;
    let team = session.team.clone();
    for listed in session.sideloader.get_dev_session().list_ios_certs(&team).await? {
        // (as isideload tells its own: by the name it asked with, and the key)
        let (Some(content), Some(machine_id)) = (&listed.cert_content, &listed.machine_id) else { continue };
        if listed.machine_name.as_deref() != Some(crate::NAME) {
            continue;
        }
        let certificate = Certificate::from_der(content.as_ref())?;
        if certificate.tbs_certificate.subject_public_key_info.subject_public_key.as_bytes() == Some(public.as_bytes()) {
            return Ok(Some(CertificateIdentity {
                machine_id: machine_id.clone(),
                machine_name: crate::NAME.into(),
                private_key: key,
                certificate,
            }));
        }
    }
    Ok(None)
}

/// The key isideload keeps for an Apple Account, by the SHA-256 of its email.
fn kept_key(storage: &dyn SideloadingStorage, email: &str) -> Result<Option<RsaPrivateKey>, Report> {
    let account: String = Sha256::digest(email.as_bytes()).iter().map(|b| format!("{b:02x}")).collect();
    Ok(match storage.retrieve_data(&format!("{account}/key"))? {
        Some(key) => Some(RsaPrivateKey::from_pkcs8_der(&key)?),
        None => None,
    })
}

pub(crate) struct Identity {
    p12: Vec<u8>,
    chain: String,
    /// When its certificate runs out, in seconds since 1970.
    pub expires: u64,
}

impl Identity {
    /// The certificate the app was just signed with, and the certificates above it.
    pub async fn of(session: &mut Session, profile: &[u8], passphrase: &str) -> Result<Self, Report> {
        let identity = ours(session).await?.ok_or_else(|| report!("the signing certificate could not be read back"))?;
        let certificate = identity.certificate.to_der()?;
        // iOS runs what Pocket signs only if the profile it was installed with names the certificate.
        if !crate::bundle::certificates(profile)?.contains(&certificate) {
            bail!("the provisioning profile does not have the signing certificate");
        }
        let chain = identity.profile_to_certificate_chain(&ProvisioningProfile::parse(profile)?)?;
        Ok(Self {
            p12: p12(&identity.private_key, &certificate, passphrase)?,
            chain: pem(&chain)?,
            expires: identity.certificate.tbs_certificate.validity.not_after.to_unix_duration().as_secs(),
        })
    }

    pub async fn give(&self, provider: &dyn IdeviceProvider, bundle_id: &str) -> Result<(), Report> {
        let mut files = HouseArrestClient::connect(provider).await?.vend_documents(bundle_id).await?;
        files.mk_dir(FOLDER).await?;
        // The chain first: the app takes both as soon as it finds the identity.
        write(&mut files, "identity-chain.pem", self.chain.as_bytes()).await?;
        // Whole or not at all: Pocket, opened meanwhile, would delete half an identity.
        write(&mut files, "identity.new", &self.p12).await?;
        files.rename(format!("{FOLDER}/identity.new"), format!("{FOLDER}/identity.p12")).await?;
        Ok(())
    }
}

async fn write(files: &mut AfcClient, name: &str, data: &[u8]) -> Result<(), Report> {
    let mut file = files.open(format!("{FOLDER}/{name}"), AfcFopenMode::WrOnly).await?;
    file.write_entire(data).await?;
    file.close().await?;
    Ok(())
}

/// The key and its certificate as every iOS reads them: with SHA-1 and 3DES, as Keychain Access and
/// `openssl pkcs12 -legacy` write them. iOS 17 cannot open one with SHA-256 and AES, isideload's
/// way. What protects the key is the way it goes (the cable) and how soon the file is gone.
fn p12(key: &RsaPrivateKey, certificate: &[u8], passphrase: &str) -> Result<Vec<u8>, Report> {
    let read = |what: &'static str| move |error: p12_keystore::error::Error| report!("the signing {what}: {error:?}");
    let certificate = p12_keystore::Certificate::from_der(certificate).map_err(read("certificate"))?;
    let private = p12_keystore::PrivateKey::from_der(key.to_pkcs8_der()?.as_bytes()).map_err(read("key"))?;
    let id = &Sha256::digest(key.n().to_bytes_be())[..8];
    let mut store = KeyStore::new();
    store.add_entry("Brighter Pocket", KeyStoreEntry::PrivateKeyChain(PrivateKeyChain::new(id, private, vec![certificate])));
    store
        .writer(passphrase)
        .encryption_algorithm(EncryptionAlgorithm::PbeWithShaAnd3KeyTripleDesCbc)
        .mac_algorithm(MacAlgorithm::HmacSha1)
        .write()
        .map_err(read("identity"))
}

fn pem(chain: &[Certificate]) -> Result<String, Report> {
    let mut text = String::new();
    for certificate in chain {
        text += &certificate.to_pem(LineEnding::LF)?;
    }
    Ok(text)
}

#[cfg(test)]
mod tests {
    use super::*;
    use isideload::sideload::cert_identity::{APPLE_ROOT, APPLE_WWDR_G3_CERTIFICATE_DER};
    use isideload::util::storage::InMemoryStorage;

    #[test]
    fn the_chain_reads_as_the_app_reads_it() {
        let chain = [APPLE_WWDR_G3_CERTIFICATE_DER, APPLE_ROOT].map(|der| Certificate::from_der(der).unwrap());
        let text = pem(&chain).unwrap();
        // PEMCertificates in PocketLocalSigning.m splits at these.
        assert_eq!(text.matches("-----BEGIN CERTIFICATE-----").count(), 2);
        assert_eq!(text.matches("-----END CERTIFICATE-----").count(), 2);
        assert!(text.is_ascii());
    }

    fn key() -> RsaPrivateKey {
        RsaPrivateKey::new(&mut rand::rngs::OsRng, 2048).unwrap()
    }

    #[test]
    fn the_key_is_read_where_the_signing_keeps_it() {
        let (storage, key) = (InMemoryStorage::new(), key());
        assert!(kept_key(&storage, "a@example.com").unwrap().is_none());
        let account: String = Sha256::digest(b"a@example.com").iter().map(|b| format!("{b:02x}")).collect();
        storage.store_data(&format!("{account}/key"), key.to_pkcs8_der().unwrap().as_bytes()).unwrap();
        assert_eq!(kept_key(&storage, "a@example.com").unwrap(), Some(key));
    }

    #[test]
    fn the_identity_is_one_ios_17_can_open() {
        let key = key();
        let data = p12(&key, APPLE_ROOT, "secret").unwrap();
        let has = |oid: &[u8]| data.windows(oid.len()).any(|w| w == oid);
        let pkcs = |rest: &[u8]| [&[0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01], rest].concat();
        assert!(has(&pkcs(&[0x0c, 0x01, 0x03])), "pbeWithSHAAnd3-KeyTripleDES-CBC");
        assert!(!has(&pkcs(&[0x05, 0x0d])), "PBES2, which iOS 17 refuses");
        assert!(has(&[0x2b, 0x0e, 0x03, 0x02, 0x1a]), "a SHA-1 MAC");
        let store = KeyStore::from_pkcs12(&data, "secret", p12_keystore::Pkcs12ImportPolicy::Strict).unwrap();
        let (_, chain) = store.private_key_chain().unwrap();
        assert_eq!(chain.key().as_der(), key.to_pkcs8_der().unwrap().as_bytes());
        assert_eq!(chain.certs()[0].as_der(), APPLE_ROOT);
        assert!(KeyStore::from_pkcs12(&data, "wrong", p12_keystore::Pkcs12ImportPolicy::Strict).is_err());
    }
}
