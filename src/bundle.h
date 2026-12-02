#pragma once
#include "common.h"
#include "json.h"
#include "openssl.h"
#include <vector>

class ZBundle
{
public:
	ZBundle();

public:
	bool SignFolder(ZSignAsset* pSignAsset,
					const string& strFolder,
					const string& strBundleId,
					const string& strBundleVersion,
					const string& strDisplayName,
					const vector<string>& arrDylibFiles,
					bool bForce,
					bool bWeakInject,
					bool bEnableCache,
					bool excludeProvisioning);

private:
	bool SignNode(jvalue& jvNode);
	void GetNodeChangedFiles(jvalue& jvNode, bool dontGenerateEmbeddedMobileProvision);
	void GetChangedFiles(jvalue& jvNode, vector<string>& arrChangedFiles);
	bool ModifyPluginsBundleId(const string& strOldBundleId, const string& strNewBundleId);
	bool ModifyBundleInfo(const string& strBundleId, const string& strBundleVersion, const string& strDisplayName);

private:
	bool FindAppFolder(const string& strFolder, string& strAppFolder);
	bool GetObjectsToSign(const string& strFolder, jvalue& jvInfo);
	bool GetSignFolderInfo(const string& strFolder, jvalue& jvNode, bool bGetName = false);

private:
	bool GenerateCodeResources(const string& strFolder, const string& executable, jvalue& jvCodeRes);
    bool ResourceHashes(const string& path, string& sha1, string& sha256);
    void InvalidateResourceHashes(const string& path);

#ifdef __APPLE__
    struct ResourceDigest {
        off_t size;
        timespec modified;
        timespec changed;
        string sha1;
        string sha256;
    };
    map<pair<dev_t, ino_t>, ResourceDigest> m_resourceDigests;
#endif

private:
	bool			m_bForceSign;
	bool			m_bWeakInject;
	ZSignAsset*		m_pSignAsset;
	vector<string>	m_arrInjectDylibs;

public:
	string			m_strAppFolder;
	string signFailedFiles;
};
