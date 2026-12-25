//
//  VariedTabbarView.swift
//  Feather
//
//  Created by samara on 11.04.2025.
//

import SwiftUI

struct VariedTabbarView: View {
	@AppStorage("Shrub.betaUI") private var _betaUI = true
	
	init() {}
	
	var body: some View {
		if _betaUI {
			BetaTabbarView()
		} else if #available(iOS 18, *) {
			ExtendedTabbarView()
		} else {
			TabbarView()
		}
	}
}
