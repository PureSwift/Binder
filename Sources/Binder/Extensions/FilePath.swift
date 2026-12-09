//
//  FilePath.swift
//  Binder
//
//  Created by Alsey Coleman Miller on 7/5/25.
//

#if canImport(System) && !canImport(Darwin)
import System
#else
import SystemPackage
#endif

public extension FilePath {
    
    static var binder: FilePath {
        .init(Binder.path)
    }
}
