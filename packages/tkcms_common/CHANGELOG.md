## Unreleased

- `purgeDeletedEntities`: an entity that fails to be purged no longer stops
  the others, the first error is thrown once all are done.
- Api command declaration model (`ApiCommandDef`, `ApiCommandAccess`,
  `ApiCommandCatalogProvider`) and the cv json schema `tkCmsCvModelJsonSchema`.
- The command catalog (`tkCmsApiCommandCatalog`, `tkCmsApiCommandCatalogHash`):
  `TkCmsServerAppV2` and `TkAppCmsServerAppBase` declare their commands
  (`commandDefs`, `TkCmsServerAppV2.baseCommandDefs`) and `info` answers the
  hash of their catalog (`ApiGetInfoResult.catalog`; left out when a
  declaration throws, `info` still answering).
- `rootMarkAsDeleted` (and `adminDeleteEntity`, `deleteEntity`) leave a
  missing entity missing and return false: they used to create a document
  holding only the deleted flags for it.

## 1.0.0

- Initial version.
