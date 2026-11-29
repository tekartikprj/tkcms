## Unreleased

- Api command declaration model (`ApiCommandDef`, `ApiCommandAccess`,
  `ApiCommandCatalogProvider`) and the cv json schema `tkCmsCvModelJsonSchema`.
- The command catalog (`tkCmsApiCommandCatalog`, `tkCmsApiCommandCatalogHash`):
  `TkCmsServerAppV2` and `TkAppCmsServerAppBase` declare their commands
  (`commandDefs`, `TkCmsServerAppV2.baseCommandDefs`) and `info` answers the
  hash of their catalog (`ApiGetInfoResult.catalog`; left out when a
  declaration throws, `info` still answering).

## 1.0.0

- Initial version.
