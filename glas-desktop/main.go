package main

import (
	"context"
	"embed"
	"os"
	"sync"

	"github.com/wailsapp/wails/v3/pkg/application"
)

//go:embed frontend/dist/*
var assets embed.FS

func main() {
	app := application.New(application.Options{
		Name:        "Glas Desktop",
		Description: "A Gleam-powered AI coding agent",
		Icon:        []byte{}, // Default icon
		Assets: application.AssetOptions{
			FS: assets,
		},
		Mac: application.MacOptions{
			TitleBar: application.TitleBarHiddenInset(),
		},
		Bind: []interface{}{
			NewAgentService(),
		},
	})

	app.NewWebviewWindow(application.WebviewWindowOptions{
		Title:            "Glas Desktop",
		Width:            1200,
		Height:           800,
		MinWidth:         800,
		MinHeight:        600,
		BackgroundColour: application.NewRGB(24, 24, 27),
	})

	app.Run()
}

// ensure context and sync imports are used at package level to satisfy
// any future expansion; these are available to all files in package main.
var (
	_ context.Context
	_ sync.RWMutex
	_ os.FileInfo
)
