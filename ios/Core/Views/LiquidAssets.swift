#if os(iOS)
import SwiftUI

struct LiquidPrecisionNote: View {
    let asset: String
    var body: some View {
        if asset != LiquidAsset.bitcoin && asset != LiquidAsset.tether {
            Hint("Unknown asset. Ibis assumes 8 decimal places. Check the asset ID and amount.", color: Ibis.amber)
        }
    }
}

struct LiquidAssetPicker: View {
    @EnvironmentObject private var model: WalletModel
    private var assets: [String] {
        let known = [LiquidAsset.bitcoin, LiquidAsset.tether]
        return known + model.liquidSnapshot.assets.keys.filter { !known.contains($0) }.sorted()
    }

    var body: some View {
        Panel {
            LabeledPicker("Asset", selection: Binding(get: { model.liquidAsset }, set: model.selectAsset)) {
                ForEach(assets, id: \.self) { key in Text(LiquidAsset.symbol(key)).tag(key) }
            }
            if model.liquidAsset != LiquidAsset.bitcoin {
                CopyText(text: model.liquidAsset)
                LiquidPrecisionNote(asset: model.liquidAsset)
                if let amount = model.liquidSnapshot.assets[LiquidAsset.bitcoin] {
                    LabeledContent(tr("Available for fees"), value: model.assetAmount(amount, asset: LiquidAsset.bitcoin))
                }
            }
        }
        .tint(PaymentRail.liquid.tint)
    }
}
#endif
