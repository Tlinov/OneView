import CoreGraphics
import Foundation
@preconcurrency import PDFKit

/// Resolves internal PDF `/Link` destinations directly from the underlying
/// `ISO 32000-1` `CGPDFDocument` dictionaries when `PDFKit` leaves named
/// LaTeX `hyperref` `/GoTo` targets (`/Catalog -> /Names -> /Dests` or `/Dests`)
/// with `PDFDestination.page == nil`.
enum PDFInternalDestinationResolver {
    struct Target {
        let boundsOnPage: CGRect
        let pageIndex: Int
        let point: CGPoint
    }

    @MainActor
    static func resolve(
        at pagePoint: CGPoint,
        on page: PDFPage,
        in document: PDFDocument,
        hitSlop: CGFloat = 2.5
    ) -> Target? {
        guard let cgDoc = document.documentRef,
              let catalog = cgDoc.catalog,
              let cgPage = page.pageRef,
              let pageDict = cgPage.dictionary
        else { return nil }

        var annotsArray: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(pageDict, "Annots", &annotsArray),
              let annots = annotsArray
        else { return nil }

        let probeRect = CGRect(
            x: pagePoint.x - hitSlop,
            y: pagePoint.y - hitSlop,
            width: hitSlop * 2,
            height: hitSlop * 2
        )

        for idx in 0 ..< CGPDFArrayGetCount(annots) {
            var annotDict: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(annots, idx, &annotDict),
                  let annot = annotDict,
                  isLinkAnnotation(annot),
                  let rect = readRect(annot, key: "Rect"),
                  rect.intersects(probeRect),
                  let destObj = destinationObject(in: annot),
                  let destArray = resolveDestinationArray(destObj, catalog: catalog),
                  let target = decodeDestination(destArray, in: cgDoc)
            else { continue }

            return Target(boundsOnPage: rect, pageIndex: target.pageIndex, point: target.point)
        }
        return nil
    }

    private static func isLinkAnnotation(_ annot: CGPDFDictionaryRef) -> Bool {
        var subtype: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(annot, "Subtype", &subtype), let subtype else {
            return false
        }
        return strcmp(subtype, "Link") == 0
    }

    private static func readRect(_ dict: CGPDFDictionaryRef, key: String) -> CGRect? {
        var rectArray: CGPDFArrayRef?
        let found = key.withCString { CGPDFDictionaryGetArray(dict, $0, &rectArray) }
        guard found, let array = rectArray, CGPDFArrayGetCount(array) >= 4 else { return nil }
        var leftVal: CGPDFReal = 0
        var bottomVal: CGPDFReal = 0
        var rightVal: CGPDFReal = 0
        var topVal: CGPDFReal = 0
        guard CGPDFArrayGetNumber(array, 0, &leftVal),
              CGPDFArrayGetNumber(array, 1, &bottomVal),
              CGPDFArrayGetNumber(array, 2, &rightVal),
              CGPDFArrayGetNumber(array, 3, &topVal)
        else { return nil }
        return CGRect(
            x: min(leftVal, rightVal),
            y: min(bottomVal, topVal),
            width: abs(rightVal - leftVal),
            height: abs(topVal - bottomVal)
        )
    }

    private static func destinationObject(in annot: CGPDFDictionaryRef) -> CGPDFObjectRef? {
        var directDest: CGPDFObjectRef?
        if CGPDFDictionaryGetObject(annot, "Dest", &directDest), let directDest {
            return directDest
        }
        var actionDict: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(annot, "A", &actionDict), let action = actionDict else {
            return nil
        }
        var actionType: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(action, "S", &actionType),
              let actionType,
              strcmp(actionType, "GoTo") == 0
        else { return nil }
        var actionDest: CGPDFObjectRef?
        guard CGPDFDictionaryGetObject(action, "D", &actionDest) else { return nil }
        return actionDest
    }

    private static func resolveDestinationArray(
        _ object: CGPDFObjectRef,
        catalog: CGPDFDictionaryRef
    ) -> CGPDFArrayRef? {
        var array: CGPDFArrayRef?
        if CGPDFObjectGetValue(object, .array, &array), let array {
            return array
        }
        var dict: CGPDFDictionaryRef?
        if CGPDFObjectGetValue(object, .dictionary, &dict), let dict {
            var inner: CGPDFObjectRef?
            if CGPDFDictionaryGetObject(dict, "D", &inner), let inner {
                return resolveDestinationArray(inner, catalog: catalog)
            }
        }
        guard let keyData = destinationNameData(from: object) else { return nil }
        if let direct = lookupInCatalogDests(keyData: keyData, catalog: catalog) {
            return resolveDestinationArray(direct, catalog: catalog)
        }
        if let treeFound = lookupInCatalogNamesTree(keyData: keyData, catalog: catalog) {
            return resolveDestinationArray(treeFound, catalog: catalog)
        }
        return nil
    }

    private static func lookupInCatalogDests(keyData: Data, catalog: CGPDFDictionaryRef) -> CGPDFObjectRef? {
        let decoded = String(data: keyData, encoding: .utf8) ?? String(data: keyData, encoding: .isoLatin1)
        guard let keyString = decoded else { return nil }
        var destsDict: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(catalog, "Dests", &destsDict), let dests = destsDict else {
            return nil
        }
        var named: CGPDFObjectRef?
        guard keyString.withCString({ CGPDFDictionaryGetObject(dests, $0, &named) }) else {
            return nil
        }
        return named
    }

    private static func lookupInCatalogNamesTree(keyData: Data, catalog: CGPDFDictionaryRef) -> CGPDFObjectRef? {
        var namesDict: CGPDFDictionaryRef?
        var destsTree: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(catalog, "Names", &namesDict),
              let names = namesDict,
              CGPDFDictionaryGetDictionary(names, "Dests", &destsTree),
              let tree = destsTree
        else { return nil }
        return lookupNameTree(tree, target: keyData, depth: 0)
    }

    private static func destinationNameData(from object: CGPDFObjectRef) -> Data? {
        var namePtr: UnsafePointer<CChar>?
        if CGPDFObjectGetValue(object, .name, &namePtr), let namePtr {
            return Data(bytes: namePtr, count: strlen(namePtr))
        }
        var strRef: CGPDFStringRef?
        guard CGPDFObjectGetValue(object, .string, &strRef),
              let str = strRef,
              let bytePtr = CGPDFStringGetBytePtr(str)
        else { return nil }
        return Data(bytes: bytePtr, count: CGPDFStringGetLength(str))
    }

    private static func lookupNameTree(
        _ node: CGPDFDictionaryRef,
        target: Data,
        depth: Int
    ) -> CGPDFObjectRef? {
        guard depth < 16 else { return nil }
        if let value = lookupDirectNamesArray(in: node, target: target) {
            return value
        }
        var kidsArray: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(node, "Kids", &kidsArray), let kids = kidsArray else {
            return nil
        }
        for idx in 0 ..< CGPDFArrayGetCount(kids) {
            var child: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(kids, idx, &child), let childDict = child else { continue }
            if let match = lookupNameTree(childDict, target: target, depth: depth + 1) {
                return match
            }
        }
        return nil
    }

    private static func lookupDirectNamesArray(in node: CGPDFDictionaryRef, target: Data) -> CGPDFObjectRef? {
        var namesArray: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(node, "Names", &namesArray), let names = namesArray else {
            return nil
        }
        let count = CGPDFArrayGetCount(names)
        var index = 0
        while index + 1 < count {
            defer { index += 2 }
            var keyStr: CGPDFStringRef?
            guard CGPDFArrayGetString(names, index, &keyStr),
                  let key = keyStr,
                  let ptr = CGPDFStringGetBytePtr(key)
            else { continue }
            let candidate = Data(bytes: ptr, count: CGPDFStringGetLength(key))
            guard candidate == target else { continue }
            var value: CGPDFObjectRef?
            if CGPDFArrayGetObject(names, index + 1, &value) {
                return value
            }
        }
        return nil
    }

    private static func decodeDestination(
        _ array: CGPDFArrayRef,
        in document: CGPDFDocument
    ) -> (pageIndex: Int, point: CGPoint)? {
        guard CGPDFArrayGetCount(array) >= 2,
              let pageIndex = resolvePageIndex(from: array, in: document),
              let cgPage = document.page(at: pageIndex + 1)
        else { return nil }

        let crop = cgPage.getBoxRect(.cropBox)
        let coords = readDestinationPoint(from: array, defaultCrop: crop)
        return (
            pageIndex: pageIndex,
            point: CGPoint(
                x: min(max(coords.x, crop.minX), crop.maxX),
                y: min(max(coords.y, crop.minY), crop.maxY)
            )
        )
    }

    private static func resolvePageIndex(from array: CGPDFArrayRef, in document: CGPDFDocument) -> Int? {
        var targetPageDict: CGPDFDictionaryRef?
        if CGPDFArrayGetDictionary(array, 0, &targetPageDict), let targetDict = targetPageDict {
            for oneBased in 1 ... document.numberOfPages where document.page(at: oneBased)?.dictionary == targetDict {
                return oneBased - 1
            }
            return nil
        }
        var zeroBasedPageNumber: CGPDFInteger = -1
        guard CGPDFArrayGetInteger(array, 0, &zeroBasedPageNumber),
              zeroBasedPageNumber >= 0,
              zeroBasedPageNumber < document.numberOfPages
        else { return nil }
        return Int(zeroBasedPageNumber)
    }

    private static func readDestinationPoint(from array: CGPDFArrayRef, defaultCrop: CGRect) -> CGPoint {
        var modeName: UnsafePointer<CChar>?
        let mode = CGPDFArrayGetName(array, 1, &modeName) && modeName != nil
            ? String(cString: modeName!)
            : "XYZ"
        var left = defaultCrop.minX
        var top = defaultCrop.maxY - 24
        switch mode {
        case "XYZ":
            var rawLeft: CGPDFReal = 0
            var rawTop: CGPDFReal = 0
            if CGPDFArrayGetNumber(array, 2, &rawLeft), rawLeft.isFinite { left = rawLeft }
            if CGPDFArrayGetNumber(array, 3, &rawTop), rawTop.isFinite { top = rawTop }
        case "FitH", "FitBH":
            var rawTop: CGPDFReal = 0
            if CGPDFArrayGetNumber(array, 2, &rawTop), rawTop.isFinite { top = rawTop }
        case "FitR":
            var rawLeft: CGPDFReal = 0
            var rawTop: CGPDFReal = 0
            if CGPDFArrayGetNumber(array, 2, &rawLeft), rawLeft.isFinite { left = rawLeft }
            if CGPDFArrayGetNumber(array, 5, &rawTop), rawTop.isFinite { top = rawTop }
        default:
            break
        }
        return CGPoint(x: left, y: top)
    }
}
